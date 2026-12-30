#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
import CoreModels
import CoreNetworking
import Foundation

/// AVFoundation sends complete caption states, including empty clears. Schedule them by item time,
/// not callback arrival.
struct NativeSubtitleTimeline {
    struct Event {
        var time: Double
        var cues: [SubtitleCue]
    }

    private(set) var events: [Event] = []
    private var nextID = 0
    static let retention: Double = 15

    mutating func reset() {
        events.removeAll(keepingCapacity: true)
    }

    mutating func receive(_ text: [SubtitleText], at time: Double, playhead: Double) -> [SubtitleCue] {
        guard time.isFinite, playhead.isFinite else { return cues }
        let newCues = text.filter { !$0.string.isEmpty }.map { text in
            defer { nextID &+= 1 }
            return SubtitleCue(id: nextID, start: time, end: .infinity, body: .text(text))
        }
        if let index = events.firstIndex(where: { $0.time >= time }) {
            if events[index].time == time {
                events[index] = Event(time: time, cues: newCues)
            } else {
                events.insert(Event(time: time, cues: newCues), at: index)
            }
        } else {
            events.append(Event(time: time, cues: newCues))
        }
        if let lastPast = events.lastIndex(where: { $0.time <= playhead - Self.retention }), lastPast > 0 {
            events.removeFirst(lastPast)
        }
        return cues
    }

    var cues: [SubtitleCue] {
        events.indices.flatMap { index in
            let end = index + 1 < events.count ? events[index + 1].time : .infinity
            return events[index].cues.map { cue in
                var cue = cue
                cue.end = end
                return cue
            }
        }
    }
}

enum NativeSubtitleText {
    static func decode(_ string: NSAttributedString) -> SubtitleText {
        var runs: [SubtitleTextRun] = []
        var bold = false
        var italic = false
        string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attributes, range, _ in
            bold = bold || bool(attributes, kCMTextMarkupAttribute_BoldStyle)
            italic = italic || bool(attributes, kCMTextMarkupAttribute_ItalicStyle)
            let color = (attributes[.init(kCMTextMarkupAttribute_ForegroundColorARGB as String)] as? [NSNumber])
                .flatMap { components -> SubtitleColor? in
                    guard components.count == 4, components.allSatisfy({ $0.doubleValue.isFinite }) else { return nil }
                    return SubtitleColor(
                        red: components[1].doubleValue, green: components[2].doubleValue,
                        blue: components[3].doubleValue, alpha: components[0].doubleValue
                    )
                }
            runs.append(.init((string.string as NSString).substring(with: range), color: color))
        }
        // An unstyled tx3g cue declares opaque white by default, so white alone does not
        // establish an inline color.
        if runs.allSatisfy({ $0.color == nil || $0.color == .white }) {
            runs = runs.map { .init($0.text) }
        }
        let attributes = string.length > 0 ? string.attributes(at: 0, effectiveRange: nil) : [:]
        return SubtitleText(runs: runs, isItalic: italic, isBold: bold, layout: layout(attributes))
    }

    /// AVFoundation preserves WebVTT percentages but drops line numbers and alignment keywords.
    /// It reports unpositioned cues as line 100, position 50.
    static func layout(_ attributes: [NSAttributedString.Key: Any]) -> SubtitleCueLayout? {
        let position = number(attributes, kCMTextMarkupAttribute_TextPositionPercentageRelativeToWritingDirection)
        let line = number(attributes, kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection)
            .flatMap { $0 == 100 ? nil : $0 }
        let size = number(attributes, kCMTextMarkupAttribute_WritingDirectionSizePercentage)
        let alignment = attributes[.init(kCMTextMarkupAttribute_Alignment as String)] as? String
        let horizontal: SubtitleAlignment.Horizontal
        if alignment == kCMTextMarkupAlignmentType_Start as String || alignment == kCMTextMarkupAlignmentType_Left as String {
            horizontal = .leading
        } else if alignment == kCMTextMarkupAlignmentType_End as String
                    || alignment == kCMTextMarkupAlignmentType_Right as String {
            horizontal = .trailing
        } else {
            horizontal = .center
        }
        guard line != nil || (position != nil && position != 50) || horizontal != .center else { return nil }

        let x = min(100, max(0, position ?? 50))
        let room = switch horizontal {
        case .leading: 100 - x
        case .trailing: x
        case .center: 2 * min(x, 100 - x)
        }
        let width = min(size ?? 100, room)
        let plane: SubtitleAlignment = switch (line != nil, horizontal) {
        case (true, .leading): .topLeft
        case (true, .center): .topCenter
        case (true, .trailing): .topRight
        case (false, .leading): .bottomLeft
        case (false, .center): .bottomCenter
        case (false, .trailing): .bottomRight
        }
        return SubtitleCueLayout(
            alignment: plane,
            anchor: CGPoint(x: x / 100, y: line.map { min(100, max(0, $0)) / 100 } ?? 1),
            boxWidth: width > 0 ? width / 100 : nil
        )
    }

    private static func bool(_ attributes: [NSAttributedString.Key: Any], _ key: CFString) -> Bool {
        (attributes[.init(key as String)] as? NSNumber)?.boolValue == true
    }

    private static func number(_ attributes: [NSAttributedString.Key: Any], _ key: CFString) -> Double? {
        guard let value = (attributes[.init(key as String)] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
        return value
    }
}

@MainActor
public final class NativeSubtitleCueOutput: NSObject, AVPlayerItemLegibleOutputPushDelegate {
    private weak var player: AVPlayer?
    private weak var item: AVPlayerItem?
    private var output: AVPlayerItemLegibleOutput?
    private var timeline = NativeSubtitleTimeline()
    private let onCues: @MainActor ([SubtitleCue]) -> Void
    private var selectionEnabled = false
    private var selectedOption: AVMediaSelectionOption?
    private var systemPresentation = false
    private var externalPlayback = false
    private var routeObservation: NSKeyValueObservation?
    private var renderingTask: Task<Void, Never>?
    private var renderingGeneration = 0
    private var style: SubtitleStyle

    public init(player: AVPlayer, item: AVPlayerItem, style: SubtitleStyle,
                onCues: @escaping @MainActor ([SubtitleCue]) -> Void) {
        self.player = player
        self.item = item
        self.style = style
        self.onCues = onCues
        externalPlayback = player.isExternalPlaybackActive
        super.init()
        replaceOutput()
        routeObservation = player.observe(\.isExternalPlaybackActive, options: [.new]) { [weak self] _, change in
            guard let active = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self, self.externalPlayback != active else { return }
                self.externalPlayback = active
                self.updateRenderingOwner()
            }
        }
    }

    private var wantsPlayerRendering: Bool { systemPresentation || externalPlayback }
    public var rendersThroughPlayer: Bool {
        output.map { !$0.suppressesPlayerRendering } ?? wantsPlayerRendering
    }
    func isSelecting(_ option: AVMediaSelectionOption) -> Bool {
        selectionEnabled && output != nil && selectedOption == option
    }

    public func select(enabled: Bool, option: AVMediaSelectionOption? = nil) {
        renderingGeneration &+= 1
        renderingTask?.cancel()
        renderingTask = nil
        selectionEnabled = enabled
        selectedOption = enabled ? option : nil
        replaceOutput()
    }

    public func updateStyle(_ style: SubtitleStyle) {
        self.style = style
        item?.textStyleRules = rendersThroughPlayer ? (style.textStyleRules() ?? []) : []
    }

    public func setSystemPresentation(_ active: Bool) {
        guard systemPresentation != active else { return }
        systemPresentation = active
        updateRenderingOwner()
    }

    public func detach() {
        renderingGeneration &+= 1
        renderingTask?.cancel()
        renderingTask = nil
        routeObservation = nil
        output?.setDelegate(nil, queue: nil)
        if let output { item?.remove(output) }
        output = nil
        item = nil
        player = nil
        selectedOption = nil
        timeline.reset()
        onCues([])
    }

    private func replaceOutput() {
        guard let item else { return }
        let previous = output
        let next = AVPlayerItemLegibleOutput()
        next.suppressesPlayerRendering = !wantsPlayerRendering
        next.textStylingResolution = .sourceAndRulesOnly
        next.advanceIntervalForDelegateInvocation = 12
        next.setDelegate(self, queue: .main)
        output = next
        previous?.setDelegate(nil, queue: nil)
        if let previous { item.remove(previous) }
        item.add(next)
        // A nil rules array can reach MediaToolbox's text-markup parser as a null CFArray
        // during a live caption handoff. Clear with an empty array.
        item.textStyleRules = rendersThroughPlayer ? (style.textStyleRules() ?? []) : []
        timeline.reset()
        onCues([])
    }

    private func updateRenderingOwner() {
        renderingGeneration &+= 1
        let generation = renderingGeneration
        renderingTask?.cancel()
        renderingTask = Task { @MainActor [weak self, weak item] in
            guard let self, let item else { return }
            let group: AVMediaSelectionGroup?
            do {
                group = try await item.asset.loadMediaSelectionGroup(for: .legible)
            } catch {
                guard !Task.isCancelled, self.item === item else { return }
                PlozzLog.playback.error("Unable to update native caption presentation ownership.")
                return
            }
            guard let group, !Task.isCancelled,
                  self.renderingGeneration == generation, self.item === item else { return }
            guard let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group),
                  !Task.isCancelled, self.renderingGeneration == generation, self.item === item else { return }
            let current = reading.option
            if let current { self.selectedOption = current }
            let selected = self.selectionEnabled ? (current ?? self.selectedOption) : nil
            item.select(nil, in: group)
            await Task.yield()
            guard !Task.isCancelled, self.renderingGeneration == generation, self.item === item else { return }
            self.replaceOutput()
            item.select(selected, in: group)
        }
    }

    nonisolated public func legibleOutput(
        _ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
        nativeSampleBuffers nativeSamples: [Any], forItemTime itemTime: CMTime
    ) {
        MainActor.assumeIsolated {
            guard self.output === output, selectionEnabled, !rendersThroughPlayer,
                  let player, let item, player.currentItem === item else { return }
            guard itemTime.seconds.isFinite, player.currentTime().seconds.isFinite else {
                PlozzLog.playback.error("Native captions supplied an invalid presentation time.")
                return
            }
            let cues = timeline.receive(strings.map(NativeSubtitleText.decode), at: itemTime.seconds,
                                        playhead: player.currentTime().seconds)
            onCues(cues)
        }
    }

    nonisolated public func outputSequenceWasFlushed(_ output: AVPlayerItemOutput) {
        MainActor.assumeIsolated {
            guard self.output === output else { return }
            timeline.reset()
            onCues([])
        }
    }
}
#endif
