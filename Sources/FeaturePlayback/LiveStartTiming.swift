import CoreModels
import Foundation

struct LiveStartTiming {
    let id: String
    private let selectedAt: TimeInterval
    private var addressAt: TimeInterval?
    private var firstFrameAt: TimeInterval?
    private var stallStartedAt: TimeInterval?
    private(set) var rebuffers = 0

    init(selectedAt: TimeInterval, id: String = String(UUID().uuidString.prefix(8))) {
        self.selectedAt = selectedAt
        self.id = id
    }

    static func requestFirstByteMilliseconds(of request: PlaybackDeliveryEvidence.Request?) -> Int? {
        request?.firstByteMilliseconds
    }

    var hasPresentedFirstFrame: Bool { firstFrameAt != nil }

    mutating func markAddressResolved(at uptime: TimeInterval) {
        if addressAt == nil { addressAt = uptime }
    }

    mutating func markFirstFrame(at uptime: TimeInterval, relayRequestFirstByteMilliseconds: Int?) -> String? { // l10n:content — LIVE_START log fields, not UI copy.
        guard firstFrameAt == nil else { return nil }
        firstFrameAt = uptime
        let address = min(max(addressAt ?? selectedAt, selectedAt), uptime)
        let selectToAddress = Self.milliseconds(address - selectedAt)
        let total = Self.milliseconds(uptime - selectedAt)
        let afterAddress = Self.milliseconds(uptime - address)
        guard let relayRequestFirstByteMilliseconds else {
            return "LIVE_START id=\(id) select→address=\(selectToAddress)ms"
                + " address→firstUpstreamByte=unknown firstByte→firstFrame=unknown"
                + " address→firstFrame=\(afterAddress)ms total=\(total)ms rebuffers=\(rebuffers)"
        }
        let toByte = min(max(0, relayRequestFirstByteMilliseconds), afterAddress)
        return "LIVE_START id=\(id) select→address=\(selectToAddress)ms"
            + " address→firstUpstreamByte=\(toByte)ms firstByte→firstFrame=\(afterAddress - toByte)ms"
            + " address→firstFrame=\(afterAddress)ms total=\(total)ms rebuffers=\(rebuffers)"
    }

    mutating func observeBuffering(_ isBuffering: Bool, at uptime: TimeInterval) -> String? { // l10n:content — LIVE_STALL log fields, not UI copy.
        guard firstFrameAt != nil else { return nil }
        if isBuffering {
            if stallStartedAt == nil {
                stallStartedAt = uptime
                rebuffers += 1
            }
            return nil
        }
        guard let started = stallStartedAt else { return nil }
        stallStartedAt = nil
        let counted = uptime - started >= LiveBufferAdaptation.minimumStallSeconds
        return "LIVE_STALL id=\(id) n=\(rebuffers) duration=\(Self.milliseconds(uptime - started))ms counted=\(counted)"
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 0 }
        return Int(min(86_400_000, max(0, (seconds * 1_000).rounded())))
    }
}
