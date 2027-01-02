import CoreGraphics
import CoreModels
import CoreNetworking
import Foundation
import Libass

struct ASSSubtitleEvent: Hashable, Sendable {
    let packet: String
    let start: Double
    let end: Double

    static func appendPackets(_ packet: String, start: Double, end: Double, to events: inout [Self]) {
        guard !packet.isEmpty else { return }
        if !packet.utf8.contains(10) {
            events.append(.init(packet: packet, start: start, end: end))
        } else {
            for line in packet.split(separator: "\n", maxSplits: 30_000) {
                events.append(.init(packet: String(line), start: start, end: end))
            }
        }
    }

}

struct ASSSubtitleFont: Sendable {
    let name: String
    let data: Data
}

struct ASSSubtitleDocument: Sendable {
    let identity: String
    let header: String
    let fonts: [ASSSubtitleFont]
    var size: CGSize
    var storageSize: CGSize?

    static func canvas(source: CGSize, viewport: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return .zero }
        let target = viewport.width > 0 && viewport.height > 0 ? viewport : source
        let scale = min(target.width / source.width, target.height / source.height,
                        3_840 / source.width, 2_160 / source.height)
        return CGSize(width: (source.width * scale).rounded(), height: (source.height * scale).rounded())
    }

    func rendererHeader() throws -> String {
        let limit = 4 * 1_024 * 1_024
        let bytes = header.utf8
        guard bytes.count > limit else { return header }
        guard bytes.count <= 32 * 1_024 * 1_024 else { throw ASSSubtitleRenderError.allocation }
        var result: [UInt8] = []
        var inEvents = false
        var start = bytes.startIndex
        while start < bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.endIndex
            let next = end == bytes.endIndex ? end : bytes.index(after: end)
            let line = bytes[start..<end]
            if line.first == 91 {
                inEvents = line.elementsEqual("[Events]".utf8) || line.elementsEqual("[Events]\r".utf8)
            }
            if !inEvents || !line.starts(with: "Comment:".utf8) {
                let retained = bytes[start..<next]
                guard retained.count <= limit - result.count else { throw ASSSubtitleRenderError.allocation }
                result.append(contentsOf: retained)
            }
            start = next
        }
        return String(decoding: result, as: UTF8.self)
    }
}

enum ASSSubtitleRenderError: Error {
    case initialization, invalidCanvas, invalidBitmap, allocation
}

actor ASSSubtitleRasterizer {
    private var context: Context?
    private var identity: String?
    private var events: Set<ASSSubtitleEvent> = []
    private var eventBytes = 0
    private var earliestEnd = Double.infinity
    private var lastPruneTime = -Double.infinity
    private var snapshot: [ASSSubtitleEvent] = []
    private var snapshotRevision: Int?
    private var admittedThrough = -Double.infinity
    private var nextCueBoundary = -Double.infinity
    private var lastTime: Double?
    private var staticUntil = Int64.min

    struct Frame: Sendable {
        let changed: Bool
        let images: [SubtitleImage]
        let renderSeconds: Double
        let addedEvents: Int
        let nextCueBoundary: Double?
    }

    func render(document: ASSSubtitleDocument, events incoming: [ASSSubtitleEvent], time: Double,
                snapshotRevision revision: Int? = nil, needsBoundary: Bool = true, forceOutput: Bool = false) throws -> Frame {
        let started = ProcessInfo.processInfo.systemUptime
        guard time.isFinite, abs(time) < Double(Int64.max) / 2_000 else { throw ASSSubtitleRenderError.invalidCanvas }
        if identity != document.identity {
            context = try Context(document: document)
            identity = document.identity
            events.removeAll(keepingCapacity: true)
            eventBytes = 0
            earliestEnd = .infinity
            lastPruneTime = -.infinity
            snapshot = []
            snapshotRevision = nil
            admittedThrough = -.infinity
            nextCueBoundary = -.infinity
            lastTime = nil
            staticUntil = .min
        }
        guard let context else { throw ASSSubtitleRenderError.initialization }
        let rewound = lastTime.map { time < $0 } ?? false
        let movedBackward = lastTime.map { time < $0 - 0.1 } ?? false
        let changedSnapshot = revision == nil || revision != snapshotRevision
        let appended = changedSnapshot && incoming.count >= snapshot.count
            && incoming.prefix(snapshot.count).elementsEqual(snapshot)
        let replaced = changedSnapshot && !appended && events.subtracting(incoming).contains { $0.end > time }
        if movedBackward || replaced {
            ass_flush_events(context.track)
            context.regionLayout = .init()
            events.removeAll(keepingCapacity: true)
            eventBytes = 0
            earliestEnd = .infinity
            lastPruneTime = -.infinity
            admittedThrough = -.infinity
        } else if events.count > 1_000 && earliestEnd < time - 2 && time >= lastPruneTime + 3 {
            ass_prune_events(context.track, Int64(((time - 2) * 1_000).rounded(.down)))
            events = events.filter { $0.end >= time - 2 }
            eventBytes = events.reduce(0) { $0 + $1.packet.utf8.count }
            earliestEnd = events.map(\.end).min() ?? .infinity
            lastPruneTime = time
        }
        lastTime = time
        let extendedWindow = time + 2 >= admittedThrough + 1
        let candidates: ArraySlice<ASSSubtitleEvent>
        if movedBackward || extendedWindow || (changedSnapshot && !appended) {
            candidates = incoming[...]
        } else if changedSnapshot {
            candidates = incoming.dropFirst(snapshot.count)
        } else {
            candidates = []
        }
        if changedSnapshot {
            snapshot = incoming
            snapshotRevision = revision
        }
        if !needsBoundary {
            nextCueBoundary = -.infinity
        } else if rewound || changedSnapshot || time >= nextCueBoundary {
            nextCueBoundary = .infinity
            for event in incoming where event.start.isFinite && event.end.isFinite && event.end > event.start {
                if event.start > time { nextCueBoundary = min(nextCueBoundary, event.start) }
                if event.end > time { nextCueBoundary = min(nextCueBoundary, event.end) }
            }
        }
        if extendedWindow { admittedThrough = time + 2 }
        var addedEvents = 0
        for event in candidates where event.start.isFinite && event.end.isFinite
            && event.end > event.start && event.end >= time - 2 && event.start <= time + 2 {
            guard events.insert(event).inserted else { continue }
            eventBytes += event.packet.utf8.count
            guard events.count <= 30_000, eventBytes <= 32 * 1_024 * 1_024 else {
                throw ASSSubtitleRenderError.allocation
            }
            try context.append(event)
            earliestEnd = min(earliestEnd, event.end)
            addedEvents += 1
        }
        let timestamp = Self.timestamp(time)
        var changed: Int32 = 0
        var composited: [SubtitleImage] = []
        if forceOutput || replaced || rewound || addedEvents > 0 || timestamp >= staticUntil {
            let images = ass_render_frame(context.renderer, context.track, timestamp, &changed)
            if forceOutput { changed = 1 }
            if changed != 0 { composited = try context.composite(images) }
            staticUntil = plozz_ass_static_until(context.track, timestamp)
        }
        return Frame(changed: changed != 0, images: composited,
                     renderSeconds: ProcessInfo.processInfo.systemUptime - started, addedEvents: addedEvents,
                     nextCueBoundary: nextCueBoundary.isFinite ? nextCueBoundary : nil)
    }

    static func timestamp(_ seconds: Double) -> Int64 {
        Int64(floor(seconds * 1_000 + 1e-6))
    }

    final class Context {
        let library: OpaquePointer
        let renderer: OpaquePointer
        let track: UnsafeMutablePointer<ASS_Track>
        let size: CGSize
        var regionLayout = ASSSubtitleRegionLayout()
        private struct ScrollMask: Hashable {
            let serial: UInt64
            let type: UInt32
            let color: UInt32
            let x, y, height: Int32
            let row: Int32
        }
        private var scrollImages: [[ScrollMask]: CGImage] = [:]
        private var scrollBytes = 0

        init(document: ASSSubtitleDocument) throws {
            guard document.size.width > 0, document.size.height > 0,
                  document.size.width <= 3_840, document.size.height <= 2_160 else {
                throw ASSSubtitleRenderError.invalidCanvas
            }
            let rendererHeader = try document.rendererHeader()
            guard document.fonts.count <= 128,
                  document.fonts.allSatisfy({ $0.data.count <= 32 * 1_024 * 1_024 }),
                  document.fonts.reduce(0, { $0 + $1.data.count }) <= 128 * 1_024 * 1_024 else {
                throw ASSSubtitleRenderError.allocation
            }
            guard let library = ass_library_init() else { throw ASSSubtitleRenderError.initialization }
            ass_set_message_cb(library, { _, _, _, _ in }, nil)
            guard let renderer = ass_renderer_init(library) else {
                ass_library_done(library)
                throw ASSSubtitleRenderError.initialization
            }
            guard let track = ass_new_track(library) else {
                ass_renderer_done(renderer)
                ass_library_done(library)
                throw ASSSubtitleRenderError.initialization
            }
            self.library = library
            self.renderer = renderer
            self.track = track
            ass_set_check_readorder(track, 0)
            size = document.size
            ass_set_frame_size(renderer, Int32(size.width), Int32(size.height))
            let storage = document.storageSize ?? size
            ass_set_storage_size(renderer, Int32(storage.width), Int32(storage.height))
            ass_set_cache_limits(renderer, 1_000, 64)
            for font in document.fonts where !font.data.isEmpty && font.data.count <= 32 * 1_024 * 1_024 {
                font.name.withCString { name in
                    font.data.withUnsafeBytes {
                        ass_add_font(library, name, $0.bindMemory(to: CChar.self).baseAddress, Int32(font.data.count))
                    }
                }
            }
            ass_set_fonts(renderer, nil, "Arial", Int32(ASS_FONTPROVIDER_CORETEXT.rawValue), nil, 1)
            var header = Array(rendererHeader.replacingOccurrences(of: "\0", with: "").utf8CString)
            let count = header.count - 1
            header.withUnsafeMutableBufferPointer {
                ass_process_codec_private(track, $0.baseAddress, Int32(count))
            }
        }

        deinit {
            ass_free_track(track)
            ass_renderer_done(renderer)
            ass_library_done(library)
        }

        func append(_ event: ASSSubtitleEvent) throws {
            guard abs(event.start) < Double(Int64.max) / 2_000,
                  event.end - event.start < Double(Int64.max) / 2_000 else {
                throw ASSSubtitleRenderError.invalidBitmap
            }
            var packets: [ASSSubtitleEvent] = []
            ASSSubtitleEvent.appendPackets(event.packet, start: event.start, end: event.end, to: &packets)
            for event in packets {
                guard event.packet.utf8.count < 1_000_000 else { throw ASSSubtitleRenderError.invalidBitmap }
                guard track.pointee.n_events < 30_000 else { throw ASSSubtitleRenderError.allocation }
                var packet = Array(event.packet.utf8CString)
                let count = packet.count - 1
                packet.withUnsafeMutableBufferPointer {
                    ass_process_chunk(track, $0.baseAddress, Int32(count),
                                      Int64((event.start * 1_000).rounded()), Int64(((event.end - event.start) * 1_000).rounded()))
                }
            }
        }

        func composite(_ first: UnsafeMutablePointer<ASS_Image>?) throws -> [SubtitleImage] {
            let canvas = CGRect(origin: .zero, size: size)
            var layers: [ASS_Image] = []
            var rectangles: [CGRect] = []
            var masks: [ScrollMask] = []
            var pointer = first
            while let image = pointer?.pointee {
                if image.w > 0, image.h > 0 {
                    let bounds = CGRect(x: Int(image.dst_x), y: Int(image.dst_y),
                                        width: Int(image.w), height: Int(image.h)).intersection(canvas)
                    if !bounds.isNull, !bounds.isEmpty {
                        var full = ASS_Image()
                        var row: Int32 = 0
                        let serial = plozz_ass_scroll_mask(renderer, pointer, &full, &row)
                        if serial != 0 {
                            masks.append(.init(serial: serial, type: image.type, color: image.color,
                                               x: full.dst_x - (layers.first?.dst_x ?? full.dst_x),
                                               y: image.dst_y, height: image.h, row: row))
                        }
                        layers.append(serial != 0 ? full : image)
                        rectangles.append(bounds)
                    }
                }
                pointer = image.next
            }
            let regions = regionLayout.regions(for: rectangles, canvas: size)
            if masks.isEmpty, !scrollImages.isEmpty {
                scrollImages.removeAll()
                scrollBytes = 0
            }
            return try regions.map { region in
                let bounds = region.bounds.integral
                let image: CGImage
                if regions.count == 1, masks.count == layers.count {
                    image = try scrollImage(layers, masks: masks, visible: bounds)
                } else {
                    image = try composite(layers, clippedBounds: rectangles, region: region)
                }
                return SubtitleImage(cgImage: image,
                                     normalizedRect: CGRect(x: bounds.minX / size.width, y: bounds.minY / size.height,
                                                            width: bounds.width / size.width, height: bounds.height / size.height),
                                     canvasSize: size, controlAvoidance: region.avoidance)
            }
        }

        private func scrollImage(_ layers: [ASS_Image], masks: [ScrollMask], visible: CGRect) throws -> CGImage {
            let rects = layers.map { CGRect(x: Int($0.dst_x), y: Int($0.dst_y), width: Int($0.w), height: Int($0.h)) }
            let full = rects.reduce(CGRect.null) { $0.union($1) }
            let indices = Array(layers.indices)
            if full.width > size.width || full.width * full.height > 2_073_600 {
                return try composite(layers, clippedBounds: rects.map { $0.intersection(visible) },
                                     region: .init(indices: indices, bounds: visible, avoidance: .fixed))
            }
            let image: CGImage
            if let cached = scrollImages[masks] {
                image = cached
            } else {
                image = try composite(layers, clippedBounds: rects,
                                      region: .init(indices: indices, bounds: full, avoidance: .fixed))
                let bytes = image.bytesPerRow * image.height
                if scrollImages.count >= 8 || scrollBytes + bytes > 16 * 1_024 * 1_024 {
                    scrollImages.removeAll()
                    scrollBytes = 0
                }
                scrollImages[masks] = image
                scrollBytes += bytes
            }
            guard let crop = image.cropping(to: visible.offsetBy(dx: -full.minX, dy: -full.minY)) else {
                throw ASSSubtitleRenderError.invalidBitmap
            }
            return crop
        }

        private func composite(_ layers: [ASS_Image], clippedBounds: [CGRect],
                               region: ASSSubtitleRegionLayout.Region) throws -> CGImage {
            let bounds = region.bounds.integral
            guard let context = CGContext(
                data: nil, width: Int(bounds.width), height: Int(bounds.height),
                bitsPerComponent: 8, bytesPerRow: Int(bounds.width) * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            ), let output = context.data?.assumingMemoryBound(to: UInt8.self) else {
                throw ASSSubtitleRenderError.allocation
            }
            let stride = context.bytesPerRow
            for index in region.indices {
                let image = layers[index]
                guard let bitmap = image.bitmap, image.stride >= image.w,
                      image.w <= 16_384, image.h <= 16_384,
                      Int64(image.stride) * Int64(image.h) <= 64 * 1_024 * 1_024 else {
                    throw ASSSubtitleRenderError.invalidBitmap
                }
                let clipped = clippedBounds[index]
                let maskOffset = (Int(clipped.minY) - Int(image.dst_y)) * Int(image.stride)
                    + Int(clipped.minX) - Int(image.dst_x)
                let outputOffset = Int(clipped.minY - bounds.minY) * stride
                    + Int(clipped.minX - bounds.minX) * 4
                plozz_ass_blend_bitmap(
                    output.advanced(by: outputOffset), stride,
                    bitmap.advanced(by: maskOffset), Int(image.stride),
                    Int(clipped.width), Int(clipped.height), image.color.byteSwapped << 8 | (image.color & 255)
                )
            }
            guard let image = context.makeImage() else { throw ASSSubtitleRenderError.allocation }
            return image
        }
    }
}

struct ASSSubtitleFramePacer {
    private var nextTime: Double?
    private var lastTime: Double?

    mutating func admit(_ time: Double, frameRate: Double?, cueBoundary: Double? = nil) -> Bool {
        let interval = 1 / min(max(frameRate.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 60, 24), 60)
        if let lastTime, time < lastTime - 0.1 {
            nextTime = nil
        }
        if let scheduled = nextTime, time < scheduled {
            guard let cueBoundary, let lastTime, lastTime < cueBoundary, time >= cueBoundary else {
                return false
            }
            nextTime = time
        }
        let next = nextTime ?? time
        nextTime = time - next < interval ? next + interval : time + interval
        lastTime = time
        return true
    }

    mutating func complete(renderSeconds: Double) {
        guard let lastTime, renderSeconds.isFinite else { return }
        nextTime = max(nextTime ?? lastTime, lastTime + min(renderSeconds / 0.7, 0.25))
    }
}

struct ASSSubtitleRenderLead {
    private var latency = 0.0
    private var lastTick: (time: Double, uptime: Double)?
    private var playbackRate = 0.0

    mutating func tick(_ time: Double, uptime: Double) {
        if let lastTick, uptime > lastTick.uptime {
            let rate = (time - lastTick.time) / (uptime - lastTick.uptime)
            playbackRate = rate.isFinite ? min(max(rate, 0), 1.5) : 0
        }
        lastTick = (time, uptime)
    }

    mutating func complete(elapsed: Double) {
        guard elapsed.isFinite, elapsed >= 0 else { return }
        latency = latency == 0 ? elapsed : (latency + elapsed) / 2
    }

    func time(for playbackTime: Double) -> Double {
        playbackTime + min(latency * playbackRate, 0.2)
    }
}

@MainActor
final class ASSSubtitleRenderer {
    private var rasterizer = ASSSubtitleRasterizer()
    private var document: ASSSubtitleDocument?
    private var events: [ASSSubtitleEvent] = []
    private var eventSnapshotRevision = 0
    private var revision = 0
    private var frameID = 0
    private var pending: Task<Void, Never>?
    private var requestedTime: Double?
    private var lastTime: Double?
    private var frameRate: Double?
    private var nextCueBoundary: Double?
    private var pacer = ASSSubtitleFramePacer()
    private var renderLead = ASSSubtitleRenderLead()
    private var failed = false
    var onFrame: (([SubtitleCue]) -> Void)?
    private(set) var sampledTime: Double?
    enum Timing {
        case immediate, scheduled, softwarePicture
        case picture(SubtitlePictureClock, SubtitlePictureClock.Frame, playingAt: Double, offset: Double)
    }
    private var timing = Timing.immediate
    private var lastPicture: Double?
    private var replacePreparedFrames = false
    private(set) var sampledDeadline: Double?

    func update(document: ASSSubtitleDocument, events: [ASSSubtitleEvent]) {
        if self.document?.identity != document.identity || self.document?.size != document.size || events.isEmpty { clear() }
        let previous = self.events
        self.document = document
        self.events = events
        eventSnapshotRevision &+= 1
        lastTime = nil

        guard case .picture(let clock, _, let now, let offset) = timing,
              let lastPicture, now <= lastPicture, let current = clock.frame(at: now),
              let prepared = clock.frame(at: lastPicture) else { return }
        let start = current.source - offset
        let preparedThrough = prepared.source - offset
        func overlaps(_ event: ASSSubtitleEvent) -> Bool { event.start <= preparedThrough && event.end > start }
        guard !events.lazy.filter(overlaps).elementsEqual(previous.lazy.filter(overlaps)) else { return }
        pending?.cancel()
        pending = nil
        self.lastPicture = nil
        replacePreparedFrames = true
    }

    func tick(_ time: Double, frameRate: Double? = nil, timing: Timing = .immediate) {
        guard !failed, document != nil, time.isFinite else { return }
        self.timing = timing
        renderLead.tick(time, uptime: ProcessInfo.processInfo.systemUptime)
        requestedTime = time
        self.frameRate = frameRate
        renderPendingFrame()
    }

    private func renderPendingFrame() {
        guard pending == nil, let document, let time = requestedTime, time != lastTime else { return }
        let renderTime: Double
        let deadline: Double?
        switch timing {
        case .picture(let clock, let target, let now, let offset):
            guard let frame = clock.nextPicture(after: lastPicture, playingAt: now, through: target) else { return }
            renderTime = frame.source - offset
            deadline = frame.presentation
            if frame.presentation == target.presentation || frame.presentation == lastPicture { requestedTime = nil }
            lastPicture = frame.presentation
        case .softwarePicture:
            renderTime = time
            deadline = nil
            requestedTime = nil
        case .scheduled:
            let edge = nextCueBoundary.flatMap { boundary -> Double? in
                guard let lastTime, lastTime < boundary, boundary <= time,
                      time - boundary <= Self.scheduleLookahead else { return nil }
                return boundary
            }
            guard edge != nil || pacer.admit(time, frameRate: frameRate, cueBoundary: nextCueBoundary) else { return }
            if edge == nil { requestedTime = nil }
            renderTime = edge ?? time
            deadline = nil
            lastPicture = nil
        case .immediate:
            guard pacer.admit(time, frameRate: frameRate, cueBoundary: nextCueBoundary) else { return }
            renderTime = renderLead.time(for: time)
            deadline = nil
            requestedTime = nil
        }
        lastTime = requestedTime == nil ? time : renderTime
        let revision = revision, events = events, eventSnapshotRevision = eventSnapshotRevision, rasterizer = rasterizer
        let forceOutput = replacePreparedFrames
        replacePreparedFrames = false
        let started = ProcessInfo.processInfo.systemUptime
        pending = Task(priority: .userInitiated) { [weak self] in
            do {
                let frame = try await rasterizer.render(document: document, events: events, time: renderTime,
                                                        snapshotRevision: eventSnapshotRevision, needsBoundary: deadline == nil,
                                                        forceOutput: forceOutput)
                guard let self, !Task.isCancelled, self.revision == revision else { return }
                pending = nil
                renderLead.complete(elapsed: ProcessInfo.processInfo.systemUptime - started)
                pacer.complete(renderSeconds: frame.renderSeconds)
                nextCueBoundary = frame.nextCueBoundary
                defer { renderPendingFrame() }
                guard frame.changed else { return }
                sampledTime = renderTime
                sampledDeadline = deadline
                onFrame?(frame.images.map {
                    self.frameID &+= 1
                    return SubtitleCue(id: self.frameID, start: 0, end: .greatestFiniteMagnitude, body: .image($0))
                })
            } catch {
                guard let self, !Task.isCancelled, self.revision == revision else { return }
                pending = nil
                requestedTime = nil
                failed = true
                sampledTime = nil
                sampledDeadline = nil
                onFrame?([])
                PlozzLog.playback.error("ASS subtitle rendering failed: \(String(describing: error))")
            }
        }
    }

    func clear() {
        revision &+= 1
        pending?.cancel()
        pending = nil
        requestedTime = nil
        timing = .immediate
        lastPicture = nil
        replacePreparedFrames = false
        document = nil
        events = []
        lastTime = nil
        frameRate = nil
        nextCueBoundary = nil
        pacer = ASSSubtitleFramePacer()
        renderLead = ASSSubtitleRenderLead()
        failed = false
        rasterizer = ASSSubtitleRasterizer()
        sampledTime = nil
        sampledDeadline = nil
        onFrame?([])
    }

    static let scheduleLookahead = 0.35
}
