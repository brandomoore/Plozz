import Foundation
import Observation

/// A cold launch can supply a URL before the viewer or accounts are known.
/// Once known, neither may be substituted while the link waits for presentation.
public struct MediaLinkInbox {
    public struct Context: Equatable {
        public let viewer: String?
        public let scope: MediaLinkRequest.Scope?
        public let ready: Bool

        public init(viewer: String?, scope: MediaLinkRequest.Scope?, ready: Bool) {
            self.viewer = viewer
            self.scope = scope
            self.ready = ready
        }
    }

    private var pending: (link: MediaDeepLink, received: Context)?
    public var hasPending: Bool { pending != nil }
    public init() {}

    public mutating func receive(_ link: MediaDeepLink, context: Context) {
        pending = (link, context)
    }

    @MainActor public mutating func take(in context: Context) -> MediaLinkRequest? {
        guard let pending else { return nil }
        if pending.received.viewer.map({ $0 != context.viewer }) == true ||
            pending.received.scope.map({ $0 != context.scope }) == true {
            self.pending = nil
            return nil
        }
        guard context.ready, let scope = context.scope else { return nil }
        self.pending = nil
        return .init(link: pending.link, scope: scope)
    }
}

@MainActor @Observable
public final class MediaLinkRequest: Identifiable {
    public struct Scope: Equatable {
        public let authorization: String
        public let identity: String
        public let hiddenLibraries: Set<String>

        public init(authorization: String, identity: String, hiddenLibraries: Set<String>) {
            self.authorization = authorization
            self.identity = identity
            self.hiddenLibraries = hiddenLibraries
        }
    }

    public let id = UUID()
    public let link: MediaDeepLink
    public let scope: Scope
    public var resolvedItem: MediaItem?

    public init(link: MediaDeepLink, scope: Scope) {
        self.link = link
        self.scope = scope
    }
}
