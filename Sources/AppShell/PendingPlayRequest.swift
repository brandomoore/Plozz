import Foundation
import Observation
import TopShelfKit
import CoreModels

@MainActor
@Observable
public final class PendingPlayRequest {
    struct Scope: Hashable, Sendable {
        let home: String
        let authorization: String
        let hiddenLibraries: Set<String>
    }

    public struct Request: Equatable, Sendable {
        public let id: UUID
        enum Destination: Sendable {
            case shelf(TopShelf.ItemReference)
            case media(MediaDeepLink, selection: MediaItemSourceIdentity?)
        }
        let destination: Destination
        var isMediaLink: Bool {
            if case .media = destination { return true }
            return false
        }
        public var reference: TopShelf.ItemReference? {
            if case let .shelf(reference) = destination { return reference }
            return nil
        }
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    private var pendingRequest: Request?
    private var latestID: UUID?
    private var mediaScope: Scope?
    @ObservationIgnored private let isAuthorized: @MainActor () -> Bool
    @ObservationIgnored private let currentScope: @MainActor (String) -> Scope?

    public var request: Request? { isAuthorized() ? pendingRequest : nil }

    public convenience init(isAuthorized: @escaping @MainActor () -> Bool = { true }) {
        self.init(currentScope: { Scope(home: $0, authorization: "", hiddenLibraries: []) },
                  isAuthorized: isAuthorized)
    }

    init(currentScope: @escaping @MainActor (String) -> Scope?, isAuthorized: @escaping @MainActor () -> Bool) {
        self.currentScope = currentScope
        self.isAuthorized = isAuthorized
    }

    public func enqueue(_ reference: TopShelf.ItemReference) {
        replace(with: .shelf(reference), scope: nil)
    }

    func enqueue(_ link: MediaDeepLink, scope: Scope? = nil) {
        replace(with: .media(link, selection: nil), scope: scope)
    }

    func select(_ item: MediaItem, for expected: Request, scope: String) {
        guard allowsPresentation(expected, scope: scope), case let .media(link, _) = expected.destination,
              let account = item.sourceAccountID else { return }
        replace(with: .media(link, selection: .init(accountID: account, itemID: item.id)), scope: mediaScope)
    }

    private func replace(with destination: Request.Destination, scope: Scope?) {
        let id = UUID()
        latestID = id
        mediaScope = scope
        pendingRequest = Request(id: id, destination: destination)
    }

    func scope(for home: String) -> Scope? { currentScope(home) }

    func beginMedia(_ expected: Request, scope: String) -> Scope? {
        guard request == expected, let current = currentScope(scope) else { return nil }
        if let mediaScope, mediaScope != current {
            pendingRequest = nil
            return nil
        }
        mediaScope = current
        return current
    }

    func allowsPresentation(_ expected: Request, scope: String) -> Bool {
        latestID == expected.id && mediaScope?.home == scope && isAuthorized() && currentScope(scope) == mediaScope
    }

    public func consume(_ expected: Request) -> Bool {
        guard request == expected else { return false }
        pendingRequest = nil
        return true
    }
}
