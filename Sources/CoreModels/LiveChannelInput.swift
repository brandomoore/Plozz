import Foundation

public enum LiveChannelInput: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    case stream(url: URL, httpHeaders: [String: String])
    case archive(url: URL, httpHeaders: [String: String], requestedDuration: TimeInterval? = nil)
    case libraryChannel(id: UUID, authorizationID: String)

    public var isArchive: Bool {
        if case .archive = self { return true }
        return false
    }

    public var description: String {
        switch self {
        case .stream: "LiveChannelInput(stream: redacted)"
        case .archive: "LiveChannelInput(archive: redacted)"
        case .libraryChannel(let id, _): "LiveChannelInput(libraryChannel: \(id))"
        }
    }

    public var debugDescription: String { description }
}

public enum LiveChannelRewindPolicy {
    public static let maximumLocalSeconds: TimeInterval = 30 * 60

    public static var reloadsToRecord: Bool {
        #if os(tvOS)
        false
        #else
        true
        #endif
    }

    package static func usesLocalRewind(
        for input: LiveChannelInput, expanded: Bool, multiview: Bool, preference: Bool
    ) -> Bool {
        guard case .stream = input else { return false }
        return expanded && !multiview && preference
    }
}

public enum LiveChannelInputError: Error, Equatable, Sendable {
    case unsupportedSource

    public var message: LocalizedStringResource {
        "This player can't play this channel source."
    }
}
