#if os(iOS) || os(tvOS)
import AVFoundation
import CoreImage
import UIKit

/// Shares the existing decoder. Only the moving tabletop mirror needs more than 2 Hz.
@MainActor
final class VideoPreviewColorSampler {
    private weak var engine: (any VideoEngine)?
    private var task: Task<Void, Never>?
    private var item: AVPlayerItem?
    private var output: AVPlayerItemVideoOutput?
    private var sourceID: ObjectIdentifier?
    private var sourceGeneration: UInt64?
    private var generation = 0
    private var lastTime: TimeInterval?
    private var worker: VideoPreviewColorWorker?
    private var sampleInFlight = false
    private enum Consumer {
        case palette(([SIMD4<Float>]) -> Void)
        case mirror((VideoPreviewColorWorker.Mirror?) -> Void)
    }
    private let consumer: Consumer
    private(set) var sampleCount = 0
    var isRunning: Bool { task != nil }

    init(publish: @escaping ([SIMD4<Float>]) -> Void) {
        consumer = .palette(publish)
    }

    init(mirror: @escaping (VideoPreviewColorWorker.Mirror?) -> Void) {
        consumer = .mirror(mirror)
    }

    deinit {
        task?.cancel()
        if let item, let output { item.remove(output) }
    }

    func update(engine: any VideoEngine, enabled: Bool) {
        if self.engine !== engine {
            stop()
            self.engine = engine
        }
        guard enabled else { stop(); return }
        guard task == nil else { return }
        let interval: Duration = switch consumer {
        case .palette: .milliseconds(500)
        case .mirror: .milliseconds(40)
        }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                await self?.sample()
                do { try await Task.sleep(for: interval) }
                catch { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        generation &+= 1
        detach()
        if !sampleInFlight { worker = nil }
    }

    private func detach() {
        if let item, let output { item.remove(output) }
        item = nil
        output = nil
        sourceID = nil
        sourceGeneration = nil
        lastTime = nil
        switch consumer {
        case .palette(let publish): publish([])
        case .mirror(let publish): publish(nil)
        }
    }

    private func sample() async {
        guard !sampleInFlight else { return }
        guard let engine, engine.hasPresentedVideoFrame else {
            if sourceID != nil { detach() }
            return
        }
        let currentItem = engine.nowPlayingPlayer?.currentItem
        let currentID = currentItem.map(ObjectIdentifier.init) ?? ObjectIdentifier(engine)
        let frameGeneration = engine.previewFrameGeneration
        if sourceID != currentID || sourceGeneration != frameGeneration {
            detach()
            sourceID = currentID
            sourceGeneration = frameGeneration
            if let currentItem {
                // Keep the native pixel format: do not request a full-size BGRA conversion on every frame.
                let newOutput = AVPlayerItemVideoOutput(outputSettings: nil)
                newOutput.suppressesPlayerRendering = false
                currentItem.add(newOutput)
                item = currentItem
                output = newOutput
                return
            }
        }
        let time = engine.nowPlayingPlayer?.currentTime().seconds ?? engine.currentTime
        if let lastTime {
            let minimumDelta: TimeInterval = switch consumer {
            case .palette: 0.1
            case .mirror: 0.025
            }
            if abs(time - lastTime) < minimumDelta { return }
        }
        let buffer: CVPixelBuffer?
        if let output, let player = engine.nowPlayingPlayer {
            let itemTime = player.currentTime()
            guard output.hasNewPixelBuffer(forItemTime: itemTime) else { return }
            buffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
        } else {
            buffer = engine.previewVideoFrame()
        }
        guard let buffer else { return }
        let ticket = generation
        let sampler = worker ?? VideoPreviewColorWorker()
        worker = sampler
        sampleInFlight = true
        defer {
            sampleInFlight = false
            if task == nil { worker = nil }
        }
        let image = CIImage(cvPixelBuffer: buffer)
        let deliver: () -> Void
        switch consumer {
        case .mirror(let publish):
            let mirror = await sampler.mirror(in: image)
            deliver = { publish(mirror) }
        case .palette(let publish):
            let colors = await sampler.colors(in: image)
            deliver = { publish(colors) }
        }
        guard !Task.isCancelled, generation == ticket, self.engine === engine,
              engine.hasPresentedVideoFrame, engine.previewFrameGeneration == frameGeneration,
              engine.nowPlayingPlayer?.currentItem === currentItem else { return }
        lastTime = time
        sampleCount += 1
        deliver()
    }
}

actor VideoPreviewColorWorker {
    struct Mirror: Sendable {
        let near: CGImage
        let far: CGImage
    }

    private let context = CIContext(options: [.cacheIntermediates: false, .priorityRequestLow: true])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let width = 24
    static let height = 14

    func mirror(in image: CIImage) -> Mirror? {
        guard !Task.isCancelled, !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        let size = CGSize(width: 128, height: 128)
        let bounds = CGRect(origin: .zero, size: size)
        let small = image.transformed(by: CGAffineTransform(
            scaleX: size.width / image.extent.width, y: size.height / image.extent.height
        )).clampedToExtent()
        // Clamp before filtering so the frame edges don't mix with transparent black.
        func blurred(_ radius: Double) -> CGImage? {
            context.createCGImage(small.applyingGaussianBlur(sigma: radius), from: bounds,
                                  format: .RGBA8, colorSpace: colorSpace)
        }
        guard let near = blurred(3), !Task.isCancelled, let far = blurred(10) else { return nil }
        return Mirror(near: near, far: far)
    }

    func colors(in image: CIImage) -> [SIMD4<Float>] {
        guard !Task.isCancelled, image.extent.width > 0, image.extent.height > 0,
              !image.extent.isInfinite else { return [] }
        let small = image.transformed(by: CGAffineTransform(
            scaleX: CGFloat(Self.width) / image.extent.width,
            y: CGFloat(Self.height) / image.extent.height
        ))
        var pixels = [UInt8](repeating: 0, count: Self.width * Self.height * 4)
        context.render(small, toBitmap: &pixels, rowBytes: Self.width * 4,
                       bounds: CGRect(x: 0, y: 0, width: Self.width, height: Self.height),
                       format: .RGBA8, colorSpace: colorSpace)
        return Self.palette(pixels)
    }

    /// Normalize chromatic pixels before averaging so dim hues do not become a gray shadow.
    nonisolated static func palette(_ pixels: [UInt8]) -> [SIMD4<Float>] {
        precondition(pixels.count == width * height * 4)
        return (0..<3).map { zone in
            var sum = SIMD3<Float>.zero
            var weight: Float = 0
            for y in 0..<height {
                for x in (zone * 8)..<((zone + 1) * 8) {
                    let offset = (y * width + x) * 4
                    let rgb = SIMD3<Float>(
                        Float(pixels[offset]), Float(pixels[offset + 1]), Float(pixels[offset + 2])
                    ) / 255
                    let maximum = max(rgb.x, rgb.y, rgb.z)
                    let minimum = min(rgb.x, rgb.y, rgb.z)
                    guard maximum > 0.025 else { continue }
                    let saturation = (maximum - minimum) / maximum
                    guard saturation > 0.08 else { continue }
                    sum += rgb / maximum * saturation
                    weight += saturation
                }
            }
            guard weight > 0 else { return .zero }
            let rgb = sum / weight
            let maximum = max(rgb.x, rgb.y, rgb.z)
            let lifted = SIMD3<Float>(repeating: 1) - (SIMD3<Float>(repeating: 1) - rgb / maximum) * 0.48
            let coverage = min(1, weight / Float(8 * height) * 4)
            return SIMD4(lifted.x, lifted.y, lifted.z, 0.9 * coverage)
        }
    }
}
#endif
