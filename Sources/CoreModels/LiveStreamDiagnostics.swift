import Foundation

public extension PlaybackDiagnostics {
    struct LiveStreamFacts: Equatable, Sendable {
        public var route: String? // l10n:content — developer-facing engine route name
        public var playlistType: String? // l10n:content — HLS protocol token
        public var behindLiveSeconds: Double?
        public var windowSeconds: Double?
        public var programDate: Date?
        public var startupSeconds: Double?
        public var tuneToFirstFrameSeconds: Double?
        public var variantSwitches: Int?
        public var segmentRequests: Int?
        public var bytesTransferred: Int64?
        public var overdueSegments: Int?
        public var errorCount: Int?
        public var lastErrorStatus: Int?
        public var variantWidth: Int?
        public var variantHeight: Int?
        public var variantBitrate: Double?

        public init(
            route: String? = nil, playlistType: String? = nil, behindLiveSeconds: Double? = nil,
            windowSeconds: Double? = nil, programDate: Date? = nil, startupSeconds: Double? = nil,
            tuneToFirstFrameSeconds: Double? = nil, variantSwitches: Int? = nil, segmentRequests: Int? = nil,
            bytesTransferred: Int64? = nil, overdueSegments: Int? = nil, errorCount: Int? = nil,
            lastErrorStatus: Int? = nil
        ) {
            self.route = route
            self.playlistType = playlistType
            self.behindLiveSeconds = behindLiveSeconds
            self.windowSeconds = windowSeconds
            self.programDate = programDate
            self.startupSeconds = startupSeconds
            self.tuneToFirstFrameSeconds = tuneToFirstFrameSeconds
            self.variantSwitches = variantSwitches
            self.segmentRequests = segmentRequests
            self.bytesTransferred = bytesTransferred
            self.overdueSegments = overdueSegments
            self.errorCount = errorCount
            self.lastErrorStatus = lastErrorStatus
        }

        public struct AccessEvent: Equatable, Sendable {
            public var playbackType: String?
            public var indicatedBitrate: Double = -1
            public var startupTime: Double
            public var mediaRequests: Int
            public var bytesTransferred: Int64
            public var downloadOverdue: Int

            public init(
                playbackType: String?, indicatedBitrate: Double = -1, startupTime: Double, mediaRequests: Int,
                bytesTransferred: Int64, downloadOverdue: Int
            ) {
                self.playbackType = playbackType
                self.indicatedBitrate = indicatedBitrate
                self.startupTime = startupTime
                self.mediaRequests = mediaRequests
                self.bytesTransferred = bytesTransferred
                self.downloadOverdue = downloadOverdue
            }
        }

        /// AVFoundation starts a new access event on each variant switch and reports
        /// unknown values as negative numbers.
        public mutating func apply(accessLog events: [AccessEvent]) {
            guard let last = events.last else { return }
            playlistType = last.playbackType.flatMap { $0.isEmpty ? nil : $0 }
            if last.indicatedBitrate > 0, last.indicatedBitrate.isFinite { variantBitrate = last.indicatedBitrate }
            if let first = events.first, first.startupTime > 0, first.startupTime.isFinite {
                startupSeconds = first.startupTime
            }
            variantSwitches = events.count - 1
            segmentRequests = events.reduce(0) { $0 + max(0, $1.mediaRequests) }
            bytesTransferred = events.reduce(0) { $0 + max(0, $1.bytesTransferred) }
            overdueSegments = events.reduce(0) { $0 + max(0, $1.downloadOverdue) }
        }

        public var windowText: String? {
            guard let windowSeconds, windowSeconds.isFinite, windowSeconds > 0 else { return nil }
            return PlaybackDiagnostics.formatTimecode(windowSeconds)
        }

        public var variantText: String? { // l10n:content — developer-facing figures
            var parts: [String] = []
            if let variantWidth, let variantHeight, variantWidth > 0, variantHeight > 0 {
                parts.append("\(variantWidth)×\(variantHeight)")
            }
            if variantBitrate != nil { parts.append(PlaybackDiagnostics.formatBitrate(variantBitrate)) }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        public var behindText: String? {
            guard let behindLiveSeconds, behindLiveSeconds.isFinite, behindLiveSeconds >= 0 else { return nil }
            return String(format: "%.1fs", behindLiveSeconds)
        }

        public var startupText: String? { // l10n:content — developer-facing timing figures
            let parts = [
                startupSeconds.map { String(format: "AVPlayer %.2fs", $0) },
                tuneToFirstFrameSeconds.map { String(format: "tune %.2fs", $0) }
            ].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        public var segmentsText: String? { // l10n:content — developer-facing counters
            guard let segmentRequests else { return nil }
            var parts = ["\(segmentRequests) req"]
            if let bytes = PlaybackDiagnostics.formatBytes(bytesTransferred) { parts.append(bytes) }
            if let overdueSegments, overdueSegments > 0 { parts.append("\(overdueSegments) late") }
            if let variantSwitches, variantSwitches > 0 { parts.append("\(variantSwitches) switches") }
            return parts.joined(separator: " · ")
        }

        public var errorsText: String? { // l10n:content — developer-facing counters
            guard let errorCount, errorCount > 0 else { return nil }
            return lastErrorStatus.map { "\(errorCount) · last \($0)" } ?? "\(errorCount)"
        }
    }
}
