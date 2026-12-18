#if os(macOS)
import CoreModels
import Foundation
import HeroKit
import Observation
import TrackerRuntime

@MainActor @Observable
final class MacMediaLinks {
    struct Choice: Identifiable {
        let request: MediaLinkRequest
        let items: [MediaItem]
        let id = UUID()
    }

    private var inbox = MediaLinkInbox()
    private(set) var request: MediaLinkRequest?
    private var selection: MediaItemSourceIdentity?
    var choice: Choice?
    var active: Bool { inbox.hasPending || request != nil || choice != nil }

    func receive(_ url: URL, in session: MacSession) {
        guard let link = MediaDeepLink.parse(url) else {
            if MediaDeepLink.hasReservedRoute(url) { cancel(); session.failure = "Title unavailable" }
            return
        }
        cancel()
        inbox.receive(link, context: session.linkContext)
        update(in: session)
    }

    func update(in session: MacSession) {
        guard active else { return }
        let context = session.linkContext
        if let pending = request ?? choice?.request, pending.scope != context.scope || !context.ready {
            cancel()
        }
        if let next = inbox.take(in: context) { request = next }
    }

    func cancel() {
        inbox = .init()
        request = nil
        choice = nil
        selection = nil
    }

    func select(_ item: MediaItem, from choices: Choice) {
        guard choice?.id == choices.id, let owner = item.sourceAccountID else { return }
        selection = .init(accountID: owner, itemID: item.id)
        choice = nil
        request = choices.request
    }

    func resolve(in session: MacSession, isCurrent: () -> Bool = { true }, open: (MediaItem) -> Void) async {
        guard let request, let root = session.library else { return }
        let accounts = root.customRowAccounts
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: request.scope.hiddenLibraries)
        func current() -> Bool {
            !Task.isCancelled && isCurrent() && self.request === request && session.library === root &&
                session.linkContext.scope == request.scope && session.linkContext.ready &&
                session.authorizesLinks(to: root) && accounts.allSatisfy { root.source($0.account.id)?.authorized == true }
        }
        defer { if self.request === request { self.request = nil; selection = nil } }
        guard current() else { return }
        let index = root.trackers?.identityIndex ?? IdentityIndexModel(
            activeAccounts: { [weak root] in root?.customRowAccounts ?? [] },
            namespace: { [weak root] in root?.viewer.namespace }, onPublish: {},
            isWarmingAllowed: { [weak root] in root?.active == true }, persistenceStore: InMemoryIdentityIndexStore()
        )
        defer { if root.trackers?.identityIndex !== index { index.reset() } }
        do {
            let matches = try await index.resolveMediaLink(request.link, accounts: accounts, scope: scope)
            guard current() else { return }
            if selection == nil, matches.count > 1 {
                choice = Choice(request: request, items: matches)
                return
            }
            guard let match = matches.first(where: { selection?.matches($0) ?? true }),
                  let id = match.sourceAccountID, let owner = root.source(id), owner.authorized else {
                throw AppError.notFound
            }
            let item = match.pinningMediaLinkSource(id)
            if request.link.play {
                let target = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: item, provider: owner.provider, scope: scope)
                guard current() else { return }
                guard !target.opensExternalSource else { throw AppError.notFound }
                open(item)
                session.play(target, version: request.link.specifiesVersion ? target.versions.first : nil)
            } else {
                open(item)
            }
        } catch {
            if current(), !(error is CancellationError), (error as? AppError) != .cancelled {
                session.failure = "Title unavailable"
            }
        }
    }
}
#endif
