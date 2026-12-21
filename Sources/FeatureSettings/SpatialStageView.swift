#if os(tvOS)
import CoreModels
import CoreNetworking
import MetalKit
import SwiftUI

struct SpatialStageState: Equatable {
    enum DisplayMode { case sidebarPreview, fullScreenTest }

    let layout: ChannelLayout
    let activeChannel: SpeakerChannel?
    let audioLevel: Float
    let mode: DisplayMode
    var previewYaw: Float = 0
    var channelLevels: SIMD16<Float>?

    static let frontAngle = Float.pi / 6
    static let sideFive = Float.pi * 110 / 180
    static let sideSeven = Float.pi / 2
    static let rearAngle = Float.pi * 145 / 180
    static let heightAngle = Float.pi * 36 / 180
    static let rearHeightAngle = Float.pi * 137 / 180

    // Stage order follows the RMS columns, not the order in which cues play.
    fileprivate static let columns: [SpeakerChannel] = [
        .frontLeft, .center, .frontRight, .surroundLeft, .surroundRight, .rearLeft, .rearRight, .subwoofer,
        .heightFrontLeft, .heightFrontRight, .heightRearLeft, .heightRearRight
    ]

    fileprivate static let heightStart = 8

    private func isPresent(_ column: Int) -> Bool {
        switch column {
        case 5, 6: layout == .sevenOne
        case Self.heightStart...: layout == .fiveOneFour
        default: true
        }
    }

    var illumination: SIMD16<Float> {
        var lights = SIMD16<Float>.zero
        guard audioLevel.isFinite, audioLevel > 0 else { return lights }
        if let activeChannel {
            if let index = Self.columns.firstIndex(of: activeChannel), isPresent(index) {
                lights[index] = 1
            }
        } else if let channelLevels {
            for i in Self.columns.indices where isPresent(i) {
                lights[i] = min(1, sqrt(max(0, channelLevels[i])) * 1.65)
            }
        }
        return lights
    }

    var elevated: Bool {
        guard let activeChannel, layout == .fiveOneFour else { return false }
        return Self.columns[Self.heightStart...].contains(activeChannel)
    }

    func angle(for channel: SpeakerChannel) -> Float? {
        guard let index = Self.columns.firstIndex(of: channel), isPresent(index) else { return nil }
        return switch channel {
        case .frontLeft: -Self.frontAngle
        case .center: 0
        case .frontRight: Self.frontAngle
        case .surroundLeft: layout == .sevenOne ? -Self.sideSeven : -Self.sideFive
        case .surroundRight: layout == .sevenOne ? Self.sideSeven : Self.sideFive
        case .rearLeft: -Self.rearAngle
        case .rearRight: Self.rearAngle
        case .heightFrontLeft: -Self.heightAngle
        case .heightFrontRight: Self.heightAngle
        case .heightRearLeft: -Self.rearHeightAngle
        case .heightRearRight: Self.rearHeightAngle
        case .subwoofer: nil
        }
    }
}

struct SpatialStageView: UIViewRepresentable {
    let state: SpatialStageState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> Renderer { Renderer(state) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.isOpaque = false
        view.layer.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.delegate = context.coordinator
        context.coordinator.prepare(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        let renderer = context.coordinator
        renderer.state = state
        renderer.still = reduceMotion
        renderer.opaque = reduceTransparency
        renderer.isLight = colorScheme == .light
        renderer.active = scenePhase == .active
        renderer.refresh(view)
    }

    static func dismantleUIView(_ view: MTKView, coordinator: Renderer) {
        view.isPaused = true
        view.delegate = nil
        coordinator.setup?.cancel()
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        var state: SpatialStageState
        var still = false
        var opaque = false
        var isLight = false
        var active = false
        var setup: Task<Void, Never>?
        private var queue: MTLCommandQueue?
        private var pipeline: MTLRenderPipelineState?
        private var animation: SpatialStageMotion
        private var previous: CFTimeInterval = 0

        init(_ state: SpatialStageState) {
            self.state = state
            animation = SpatialStageMotion(state)
        }

        static func makePipeline(device: MTLDevice) async throws -> MTLRenderPipelineState {
            guard let url = Bundle.main.url(forResource: "SpatialStage", withExtension: "metal", subdirectory: "HDMITests")
            else { throw CocoaError(.fileNoSuchFile) }
            let source = try String(contentsOf: url, encoding: .utf8)
            let library = try await device.makeLibrary(source: source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "stageVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "stageFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try await device.makeRenderPipelineState(descriptor: descriptor)
        }

        func prepare(_ view: MTKView) {
            guard let device = view.device, let queue = device.makeCommandQueue() else {
                PlozzLog.app.error("Spatial stage: Metal device or queue unavailable")
                return
            }
            self.queue = queue
            setup = Task { [weak self, weak view] in
                do {
                    let pipeline = try await Self.makePipeline(device: device)
                    guard let self, let view, !Task.isCancelled else { return }
                    self.pipeline = pipeline
                    self.refresh(view)
                } catch {
                    if !Task.isCancelled { PlozzLog.app.error("Spatial stage: shader setup failed (\((error as NSError).code))") }
                }
            }
        }

        func refresh(_ view: MTKView) {
            view.preferredFramesPerSecond = state.mode == .sidebarPreview ? 24 : 60
            view.enableSetNeedsDisplay = still
            view.isPaused = !active || still || pipeline == nil
            if still && active { view.setNeedsDisplay() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard active, let pipeline, let buffer = queue?.makeCommandBuffer(),
                  let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = CACurrentMediaTime()
            let dt = Float(min(now - previous, 0.1))
            previous = now
            animation.update(state, dt: dt, still: still)
            var uniforms = animation.uniforms(size: view.drawableSize, opaque: opaque, isLight: isLight)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SpatialStageMotion.Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}

struct SpatialStageMotion {
    struct Uniforms {
        var viewport: SIMD4<Float>
        var light: SIMD4<Float>
        var effects: SIMD4<Float>
        var front: SIMD4<Float>
        var sides: SIMD4<Float>
        var channelA: SIMD4<Float>
        var channelB: SIMD4<Float>
        var heights: SIMD4<Float>
        var overhead: SIMD4<Float>
        var pulseA: SIMD4<Float>
        var pulseB: SIMD4<Float>
        var pulseHeights: SIMD4<Float>
        var lowerRibbon: SIMD64<Float>
        var upperRibbon: SIMD64<Float>
    }

    // Let sound travel away from each lens in both directions. A fractional
    // step spreads the light as it travels, leaving a soft tail behind each note.
    private struct Ribbon {
        var clockwise = SIMD64<Float>.zero
        var counter = SIMD64<Float>.zero

        mutating func advance(_ dt: Float) {
            let steps = max(1, Int(ceil(dt * 40)))
            let fraction = dt * 30 / Float(steps)
            let decay = exp(-dt * 2.7 / Float(steps))
            for _ in 0..<steps {
                var next = SIMD64<Float>.zero
                var previous = SIMD64<Float>.zero
                for i in 0..<64 {
                    next[i] = clockwise[(i + 63) % 64]
                    previous[i] = counter[(i + 1) % 64]
                }
                clockwise = (clockwise + (next - clockwise) * fraction) * decay
                counter = (counter + (previous - counter) * fraction) * decay
            }
        }

        mutating func emit(at angle: Float, strength: Float) {
            let i = Int((angle * (32 / Float.pi)).rounded()) + 64
            for offset in -1...1 {
                let index = (i + offset) % 64
                let value = strength * (offset == 0 ? 1 : 0.72)
                clockwise[index] = max(clockwise[index], value)
                counter[index] = max(counter[index], value)
            }
        }
    }

    private var layout: Float
    private var heightPresence: Float
    private var elevation: Float = 0
    private var startElevation: Float = 0
    private var yaw: Float
    private var angle: Float = 0
    private var trail: Float = 0
    private var lit: Float = 0
    private var bass: Float = 0
    private var wave: Float = 0
    private var lastBassCue = false
    private var clock: Float = 0
    private var level: Float = 0
    private var ensemble: Float = 0
    private var channels = SIMD16<Float>.zero
    private var attack = SIMD16<Float>.zero
    private var sustain = SIMD16<Float>.zero
    private var lowerRibbon = Ribbon()
    private var upperRibbon = Ribbon()
    private var pulse: SIMD16<Float> {
        simd_clamp(attack * 0.4 + (attack - sustain) * 2.9, .zero, .one)
    }
    private var destination: Float?
    private var origin: Float = 0
    private var travel: Float = 0
    private var elapsed: Float = 0
    private let front: SIMD4<Float>
    private let sides: SIMD4<Float>

    init(_ state: SpatialStageState) {
        layout = state.layout == .sevenOne ? 1 : 0
        heightPresence = state.layout == .fiveOneFour ? 1 : 0
        yaw = state.mode == .sidebarPreview ? state.previewYaw : 0
        front = .init(-SpatialStageState.frontAngle, 0, SpatialStageState.frontAngle, 0)
        sides = .init(SpatialStageState.sideFive, SpatialStageState.sideSeven,
                      SpatialStageState.rearAngle, SpatialStageState.rearHeightAngle)
    }

    mutating func update(_ state: SpatialStageState, dt: Float, still: Bool) {
        let ease: Float = still ? 1 : 1 - exp(-dt * 9)
        let target = state.activeChannel.flatMap(state.angle)
        let lfe = state.activeChannel == .subwoofer
        let all = state.activeChannel == nil && state.channelLevels != nil
        ensemble += ((all ? 1 : 0) - ensemble) * ease
        let illumination = state.illumination
        channels += (illumination - channels) * ease
        layout += ((state.layout == .sevenOne ? 1 : 0) - layout) * ease
        heightPresence += ((state.layout == .fiveOneFour ? 1 : 0) - heightPresence) * ease
        yaw += ((state.mode == .sidebarPreview ? state.previewYaw : 0) - yaw) * ease
        let playing = all || lfe || target != nil
        let targetLevel = playing && state.audioLevel.isFinite ? min(1, max(0, state.audioLevel)) : 0
        // Brightness saturates early. Follow the RMS levels separately
        // so a fresh note can swell even when its lens is already fully lit.
        if still {
            attack = .zero
            sustain = .zero
        } else {
            let levels = targetLevel > 0 ? (state.channelLevels ?? .zero) : .zero
            let notes = all ? levels : levels * illumination
            attack += (notes - attack) * (1 - exp(-dt * 32))
            sustain += (notes - sustain) * (1 - exp(-dt * 5))
        }
        let response: Float = targetLevel > level ? 12 : 6
        level += (targetLevel - level) * (still ? 1 : 1 - exp(-dt * response))
        if level < 0.001 { level = 0 }
        if still || level == 0 {
            lowerRibbon = Ribbon()
            upperRibbon = Ribbon()
        } else {
            lowerRibbon.advance(dt)
            upperRibbon.advance(dt)
            let accents = pulse
            for (i, channel) in SpatialStageState.columns.enumerated() where accents[i] > 0 {
                guard let azimuth = state.angle(for: channel) else { continue }
                if i >= SpatialStageState.heightStart {
                    upperRibbon.emit(at: azimuth, strength: accents[i])
                } else {
                    lowerRibbon.emit(at: azimuth, strength: accents[i])
                }
            }
        }
        let targetElevation: Float = state.elevated ? 1 : 0
        if destination != target, let target {
            origin = destination == nil ? target : angle
            startElevation = destination == nil ? targetElevation : elevation
            travel = atan2(sin(target - origin), cos(target - origin))
            elapsed = 0
        }
        destination = target
        if target != nil {
            // A finite minimum-jerk arc starts and lands at rest. Sample the
            // same curve behind the head so the tail is frame-rate independent.
            let duration = 0.32 + 0.12 * abs(travel)
            elapsed = still ? duration + 0.2 : elapsed + dt
            let progress = Self.glide(elapsed / duration)
            angle = origin + travel * progress
            elevation = startElevation + (targetElevation - startElevation) * progress
            trail = angle - (origin + travel * Self.glide((elapsed - 0.16) / duration))
        }
        if target == nil || still { trail = 0 }
        lit += ((target == nil ? 0 : 1) - lit) * ease
        if lfe != lastBassCue || (!all && !lfe) { wave = 0 }
        lastBassCue = lfe
        bass += ((lfe ? 1 : 0) - bass) * ease
        if still {
            wave = 0.5
        } else {
            if level > 0 {
                clock += dt * (0.65 + 0.55 * level)
                if lfe || all { wave += dt * 0.55 }
            }
        }
    }

    private static func glide(_ progress: Float) -> Float {
        let t = min(1, max(0, progress))
        return t * t * t * (10 + t * (-15 + 6 * t))
    }

    func uniforms(size: CGSize, opaque: Bool, isLight: Bool = false) -> Uniforms {
        let pulse = self.pulse
        return .init(viewport: .init(Float(size.width), Float(size.height), clock, layout),
                     light: .init(angle + yaw, lit, max(-0.75, min(0.75, trail)), level),
                     effects: .init(yaw, bass, wave, opaque ? 1 : 0),
                     front: .init(front.x, front.y, front.z, ensemble), sides: sides,
                     channelA: channels.lowHalf.lowHalf, channelB: channels.lowHalf.highHalf,
                     heights: channels.highHalf.lowHalf,
                     overhead: .init(heightPresence, elevation, SpatialStageState.heightAngle, isLight ? 1 : 0),
                     pulseA: pulse.lowHalf.lowHalf, pulseB: pulse.lowHalf.highHalf, pulseHeights: pulse.highHalf.lowHalf,
                     lowerRibbon: lowerRibbon.clockwise + lowerRibbon.counter,
                     upperRibbon: upperRibbon.clockwise + upperRibbon.counter)
    }
}
#endif
