import CoreModels
import Foundation

public struct LiveTVGuideIdleFade: Equatable, Sendable {
    public static let idleDelay: TimeInterval = 15

    public struct Conditions: Equatable, Sendable {
        public var isActive: Bool
        public var hasPictureUnderGuide: Bool
        public var guideHasFocus: Bool
        public var isFullScreen: Bool
        public var isMultiview: Bool
        public var isSearching: Bool
        public var hasPresentation: Bool
        public var usesAssistiveTechnology: Bool
        public var autoHide: PlaybackControlsAutoHide

        public init(
            isActive: Bool, hasPictureUnderGuide: Bool, guideHasFocus: Bool, isFullScreen: Bool, isMultiview: Bool,
            isSearching: Bool, hasPresentation: Bool, usesAssistiveTechnology: Bool, autoHide: PlaybackControlsAutoHide
        ) {
            self.isActive = isActive
            self.hasPictureUnderGuide = hasPictureUnderGuide
            self.guideHasFocus = guideHasFocus
            self.isFullScreen = isFullScreen
            self.isMultiview = isMultiview
            self.isSearching = isSearching
            self.hasPresentation = hasPresentation
            self.usesAssistiveTechnology = usesAssistiveTechnology
            self.autoHide = autoHide
        }

        public var allowsFading: Bool { allowsFading(isFaded: false) }

        public func allowsFading(isFaded: Bool) -> Bool {
            isActive && hasPictureUnderGuide && (guideHasFocus || isFaded) && !isFullScreen && !isMultiview && !isSearching
                && !hasPresentation && !usesAssistiveTechnology && autoHide.allowsHiding(paused: false)
        }
    }

    public private(set) var isFaded = false
    public private(set) var canFade = false
    private var idleSince: TimeInterval?

    public init() {}

    public mutating func update(canFade: Bool, at time: TimeInterval) {
        guard canFade != self.canFade else { return }
        self.canFade = canFade
        if canFade {
            idleSince = max(idleSince ?? time, time)
        } else {
            isFaded = false
        }
    }

    public mutating func input(at time: TimeInterval) -> Bool {
        idleSince = max(idleSince ?? time, time)
        guard isFaded else { return false }
        isFaded = false
        return true
    }

    public func fadeDeadline(delay: TimeInterval = idleDelay) -> TimeInterval? {
        guard canFade, !isFaded, let idleSince else { return nil }
        return idleSince + delay
    }

    public mutating func fadeIfIdle(at now: TimeInterval, delay: TimeInterval = idleDelay) -> Bool {
        guard let deadline = fadeDeadline(delay: delay), now >= deadline else { return false }
        isFaded = true
        return true
    }
}
