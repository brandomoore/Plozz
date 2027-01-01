#if os(tvOS)
#if DEBUG
import CoreNetworking
import Foundation
import Observation
import SwiftUI
import UIKit

public enum LiveTVDebugRemoteCommand: Equatable, Sendable {
    case open
    case tune(name: String, group: String?)
    case guide
    case quickMenu
    case panel
    case focus(name: String, group: String?)
    case back
    case wake
    case search(query: String)
    case select(row: Int)
    case display(channelList: Bool)
    case stop

    public var name: String {
        switch self {
        case .open: "open"
        case .tune: "tune"
        case .guide: "guide"
        case .quickMenu: "quickmenu"
        case .panel: "panel"
        case .focus: "focus"
        case .back: "back"
        case .wake: "wake"
        case .search: "search"
        case .select: "select"
        case .display: "display"
        case .stop: "stop"
        }
    }
}

public enum LiveTVDebugRemoteParseResult: Equatable, Sendable {
    case command(LiveTVDebugRemoteCommand)
    case rejected(command: String, reason: String)
}

public enum LiveTVDebugRemoteOutcome: Equatable, Sendable {
    case ok
    case ignored(String)

    var logValue: String {
        switch self {
        case .ok: "ok"
        case let .ignored(reason): "ignored:\(reason)"
        }
    }
}

public struct LiveTVDebugRemoteChannelKey: Equatable, Sendable {
    public let id: String
    public let name: String
    public let groups: [String]

    public init(id: String, name: String, groups: [String]) {
        self.id = id
        self.name = name
        self.groups = groups
    }
}

public enum LiveTVDebugRemoteMatch: Equatable, Sendable {
    case match(id: String)
    case missing
    case ambiguous
}

struct LiveTVDebugRemoteRefusal: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

public enum LiveTVDebugRemoteParser {
    public static let scheme = "plozz-debug"
    static let host = "livetv"

    public static func parse(_ url: URL) -> LiveTVDebugRemoteParseResult? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .rejected(command: "", reason: "malformed-url")
        }
        let segments = components.path.split(separator: "/").map(String.init)
        guard segments.count == 1, let name = segments.first else {
            return .rejected(command: segments.first ?? "", reason: segments.isEmpty ? "missing-command" : "unknown-command")
        }
        switch name {
        case "open": return .command(.open)
        case "guide": return .command(.guide)
        case "quickmenu": return .command(.quickMenu)
        case "panel": return .command(.panel)
        case "back": return .command(.back)
        case "wake": return .command(.wake)
        case "stop": return .command(.stop)
        case "display":
            let modes = (components.queryItems ?? []).filter { $0.name == "mode" }
            switch modes.count == 1 ? modes[0].value : nil {
            case "list": return .command(.display(channelList: true))
            case "guide": return .command(.display(channelList: false))
            default: return .rejected(command: name, reason: "invalid-mode")
            }
        case "select":
            let rows = (components.queryItems ?? []).filter { $0.name == "row" }
            guard rows.count <= 1 else { return .rejected(command: name, reason: "duplicate-row") }
            guard let text = rows.first?.value else { return .command(.select(row: 0)) }
            guard let row = Int(text), row >= 0 else { return .rejected(command: name, reason: "invalid-row") }
            return .command(.select(row: row))
        case "search":
            let queries = (components.queryItems ?? []).filter { $0.name == "q" }
            guard queries.count == 1, let query = queries[0].value, !query.isEmpty else {
                return .rejected(command: name, reason: queries.count > 1 ? "duplicate-query" : "missing-query")
            }
            return .command(.search(query: query))
        case "tune", "focus":
            let items = components.queryItems ?? []
            let names = items.filter { $0.name == "name" }
            let groups = items.filter { $0.name == "group" }
            guard names.count == 1, let channelName = names[0].value, !channelName.isEmpty else {
                return .rejected(command: name, reason: names.count > 1 ? "duplicate-name" : "missing-name")
            }
            guard groups.count <= 1 else { return .rejected(command: name, reason: "duplicate-group") }
            let group = groups.first?.value
            if let group, group.isEmpty { return .rejected(command: name, reason: "empty-group") }
            return .command(name == "tune" ? .tune(name: channelName, group: group) : .focus(name: channelName, group: group))
        default:
            return .rejected(command: name, reason: "unknown-command")
        }
    }

    public static func resolve(
        name: String, group: String?, in channels: [LiveTVDebugRemoteChannelKey]
    ) -> LiveTVDebugRemoteMatch {
        var found: String?
        for channel in channels where channel.name == name && (group.map { channel.groups.contains($0) } ?? true) {
            if found != nil { return .ambiguous }
            found = channel.id
        }
        return found.map { .match(id: $0) } ?? .missing
    }
}

@MainActor
@Observable
public final class LiveTVDebugRemote {
    public static let shared = LiveTVDebugRemote()

    public struct Delivery: Equatable, Sendable {
        public let id: Int
        public let command: LiveTVDebugRemoteCommand
    }

    public private(set) var delivery: Delivery?
    private var nextID = 0
    private var claimedID = -1
    private var mountedScreens = 0

    private init() {}

    @discardableResult
    public func handle(url: URL) -> Bool {
        guard let parsed = LiveTVDebugRemoteParser.parse(url) else { return false }
        switch parsed {
        case let .rejected(command, reason):
            Self.log(command: command, outcome: .ignored(reason))
        case let .command(command):
            guard mountedScreens > 0 || command == .open else {
                Self.log(command: command.name, outcome: .ignored("live-tv-not-mounted"))
                return true
            }
            nextID += 1
            delivery = Delivery(id: nextID, command: command)
        }
        return true
    }

    func claim(_ delivery: Delivery) -> Bool {
        guard delivery.id > claimedID else { return false }
        claimedID = delivery.id
        return true
    }

    func screenAppeared() { mountedScreens += 1 }
    func screenDisappeared() { mountedScreens = max(0, mountedScreens - 1) }

    static func log(command: String, outcome: LiveTVDebugRemoteOutcome) {
        PlozzLog.app.info("LIVE_TV event=debugRemote cmd=\(command) result=\(outcome.logValue)")
    }

    func finish(_ command: LiveTVDebugRemoteCommand, _ outcome: LiveTVDebugRemoteOutcome) {
        Self.log(command: command.name, outcome: outcome)
    }
}

struct LiveTVDebugRemoteReceiver: ViewModifier {
    let perform: (LiveTVDebugRemoteCommand) -> LiveTVDebugRemoteOutcome
    private let remote = LiveTVDebugRemote.shared

    func body(content: Content) -> some View {
        content
            .onAppear { remote.screenAppeared() }
            .onDisappear { remote.screenDisappeared() }
            .onChange(of: remote.delivery, initial: true) { _, delivery in
                guard let delivery, delivery.command != .open, remote.claim(delivery) else { return }
                remote.finish(delivery.command, perform(delivery.command))
            }
    }
}

public struct LiveTVDebugRemoteOpenRouter: View {
    let open: () -> Bool
    private let remote = LiveTVDebugRemote.shared

    public init(open: @escaping () -> Bool) { self.open = open }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: remote.delivery, initial: true) { _, delivery in
                guard let delivery, delivery.command == .open, remote.claim(delivery) else { return }
                remote.finish(.open, open() ? .ok : .ignored("live-tv-unavailable"))
            }
    }
}
#endif
#endif
