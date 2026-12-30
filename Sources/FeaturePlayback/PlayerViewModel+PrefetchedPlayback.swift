#if canImport(AVFoundation)
import CoreModels
import CoreNetworking
import PlaybackSelectionKit

extension PlayerViewModel {
    /// Adopt both the routed engine choice and resolved request. Repeating playbackInfo can
    /// create a second server session.
    public struct PrefetchedPlayback: Sendable {
        public let itemID: String
        public let request: PlaybackRequest
        public let engineKind: PlaybackEngineKind
        /// Header-probed range for deciding whether the outgoing display criteria can
        /// survive a direct-file handoff.
        public let prefetchedDynamicRange: SourceDynamicRange?
        public let inheritedPreservedDynamicRange: SourceDynamicRange?
        public let keptDisplayRange: SourceDynamicRange?
        public init(
            itemID: String,
            request: PlaybackRequest,
            engineKind: PlaybackEngineKind,
            prefetchedDynamicRange: SourceDynamicRange? = nil,
            inheritedPreservedDynamicRange: SourceDynamicRange? = nil,
            keptDisplayRange: SourceDynamicRange? = nil
        ) {
            self.itemID = itemID
            self.request = request
            self.engineKind = engineKind
            self.prefetchedDynamicRange = prefetchedDynamicRange
            self.inheritedPreservedDynamicRange = inheritedPreservedDynamicRange
            self.keptDisplayRange = keptDisplayRange
        }

        public func withPrefetchedDynamicRange(
            _ range: SourceDynamicRange?
        ) -> Self {
            Self(
                itemID: itemID,
                request: request,
                engineKind: engineKind,
                prefetchedDynamicRange: range,
                inheritedPreservedDynamicRange: inheritedPreservedDynamicRange,
                keptDisplayRange: keptDisplayRange
            )
        }

        public func inheritingPreservedDisplayMode(_ inherits: Bool, keepingRange: Bool = false) -> Self {
            Self(
                itemID: itemID,
                request: request,
                engineKind: engineKind,
                prefetchedDynamicRange: prefetchedDynamicRange,
                inheritedPreservedDynamicRange: inherits ? handoffRange : nil,
                keptDisplayRange: keepingRange || inherits ? handoffRange : nil
            )
        }

        public var handoffRange: SourceDynamicRange? {
            prefetchedDynamicRange
                ?? SourceDynamicRange.providerHint(from: request.sourceMetadata)
        }
    }
}
#endif
