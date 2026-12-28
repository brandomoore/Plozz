#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import Foundation
import HeroKit
import HomeWidgetRuntime
import Observation
import SwiftUI
import TrackerRuntime

@MainActor @Observable
final class MacMediaLinks {
    struct Choice: Identifiable {
        let request: MediaLinkRequest
        let items: [MediaItem]
        let id = UUID()
    }

    struct Playback: Identifiable {
        let request: MediaLinkRequest
        let item: MediaItem
        let version: MediaVersion?
        let id = UUID()
    }

    private var inbox = MediaLinkInbox()
    private var widgetTap: URL?
    private var widgetScope: String?
    private(set) var request: MediaLinkRequest?
    private var selection: MediaItemSourceIdentity?
    private var outgoing: MacPlayer?
    private(set) var choice: Choice?
    private(set) var resume: Playback?
    private var preparing: Playback?
    var ownsResumeDecision: Bool { preparing != nil }
    @ObservationIgnored private weak var preparingSession: MacSession?
    var active: Bool { widgetTap != nil || inbox.hasPending || request != nil || choice != nil || resume != nil || preparing != nil }

    func receive(_ url: URL, in session: MacSession) {
        guard session.mediaLinks === self else { return }
        if url.scheme == "plozz", url.host == "widget" {
            cancel()
            guard session.homeWidgets.store != nil, !session.offlineMode, !session.switchingProfile else { return }
            widgetTap = url
            outgoing = session.player
            return
        }
        guard let link = MediaDeepLink.parse(url) else {
            if MediaDeepLink.hasReservedRoute(url) { cancel(); session.failure = "Title unavailable" }
            return
        }
        receive(link, in: session)
    }

    func receive(_ link: MediaDeepLink, in session: MacSession) {
        guard session.mediaLinks === self else { return }
        cancel()
        inbox.receive(link, context: session.linkContext)
        update(in: session)
    }

    struct WidgetRequest: Equatable {
        let url: URL
        let context: MediaLinkInbox.Context
        let revision: UInt64
        let releases: UUID
    }

    func widgetRequest(in session: MacSession) -> WidgetRequest? {
        guard let widgetTap, let root = session.library, session.linkContext.ready else { return nil }
        return .init(url: widgetTap, context: session.linkContext, revision: session.homeWidgets.revision,
                     releases: root.feeds.releaseRevision)
    }

    func resolveWidget(_ tap: WidgetRequest, in session: MacSession, isCurrent: () -> Bool = { true },
                       open: (MediaItem) -> Void) async {
        guard session.mediaLinks === self, let root = session.library, let store = session.homeWidgets.store,
              widgetRequest(in: session) == tap else { return }
        let snapshot = await Task.detached(priority: .userInitiated) { store.loadCurrent() }.value
        guard !Task.isCancelled, widgetRequest(in: session) == tap, session.library === root else { return }
        guard isCurrent(), outgoing === session.player, let scope = session.homeWidgetScope, scope == session.homeWidgets.scope,
              let route = snapshot?.route(for: tap.url, authorizedScope: scope) else { cancel(); return }
        switch route {
        case .watching(let destination):
            guard MediaDeepLink.parse(destination)?.isExact == true else { cancel(); return }
            receive(destination, in: session)
            widgetScope = scope
        case .upcoming(let id):
            guard let releases = session.widgetInput(in: root, scope: scope).upcoming else {
                if root.upcoming.failedSourceCount > 0 { cancel(); session.failure = "Title unavailable" }
                return
            }
            cancel()
            guard let release = releases.first(where: { HomeWidgetCards.upcomingID($0) == id }),
                  root.source(release.item.sourceAccountID)?.authorized == true else {
                session.failure = "Title unavailable"
                return
            }
            if session.player?.isMusic == false { session.closePlayer() }
            open(release.item)
        }
    }

    private func widgetAuthorized(in session: MacSession) -> Bool {
        widgetScope == nil || widgetScope == session.homeWidgetScope
    }

    func update(in session: MacSession) {
        guard session.mediaLinks === self, active else { return }
        if let preparing {
            if !authorized(preparing, in: session) { cancel() }
            return
        }
        let context = session.linkContext
        if let pending = request ?? choice?.request ?? resume?.request,
           pending.scope != context.scope || !context.ready || outgoing !== session.player {
            cancel()
        }
        if let next = inbox.take(in: context) {
            outgoing = session.player
            request = next
        }
    }

    func cancel() {
        widgetTap = nil
        widgetScope = nil
        inbox = .init()
        request = nil
        choice = nil
        resume = nil
        selection = nil
        outgoing = nil
        preparingSession?.cancelPreparation()
        finishPreparation()
    }

    func finishPreparation() {
        preparing = nil
        preparingSession = nil
    }

    // Negotiation outlives the browser task, including while the version picker is open.
    func checkPreparation(in session: MacSession, source: MacLibrary) throws {
        try Task.checkCancellation()
        guard let preparing else { return }
        guard preparingSession === session, authorized(preparing, in: session),
              session.library?.source(preparing.item.sourceAccountID) === source else { throw AppError.accessRestricted }
    }

    private func authorized(_ playback: Playback, in session: MacSession) -> Bool {
        guard session.mediaLinks === self, widgetAuthorized(in: session), !session.switchingProfile, !session.needsSetup,
              !session.choosingServer, !session.importing, session.linkContext.scope == playback.request.scope,
              let root = session.library, let id = playback.item.sourceAccountID, let owner = root.source(id)
        else { return false }
        return owner.viewer === root.viewer && owner.authorized && session.authorizesLinks(to: root)
    }

    func choose(_ playback: Playback, restart: Bool, in session: MacSession) {
        guard session.mediaLinks === self, resume?.id == playback.id else { return }
        resume = nil
        defer { outgoing = nil }
        guard session.linkContext.ready, outgoing === session.player,
              authorized(playback, in: session) else { return }
        start(playback, restart: restart, in: session)
    }

    private func start(_ playback: Playback, restart: Bool, in session: MacSession) {
        session.play(playback.item, version: playback.version, restart: restart)
        if session.busy {
            preparing = playback
            preparingSession = session
        }
    }

    func select(_ item: MediaItem, from choices: Choice) {
        guard choice?.id == choices.id, let owner = item.sourceAccountID,
              choices.items.contains(where: { $0.id == item.id && $0.sourceAccountID == owner }) else { return }
        selection = .init(accountID: owner, itemID: item.id)
        choice = nil
        request = choices.request
    }

    func resolve(in session: MacSession, isCurrent: () -> Bool = { true }, open: (MediaItem) -> Void) async {
        guard session.mediaLinks === self, !Task.isCancelled, let request, let root = session.library else { return }
        let accounts = root.customRowAccounts
        let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: request.scope.hiddenLibraries)
        func current() -> Bool {
            !Task.isCancelled && isCurrent() && self.request === request && session.library === root &&
                widgetAuthorized(in: session) && (request.link.videoAction == nil || !session.offlineMode) &&
                outgoing === session.player &&
                session.linkContext.scope == request.scope && session.linkContext.ready &&
                session.authorizesLinks(to: root) && accounts.allSatisfy { root.source($0.account.id)?.authorized == true }
        }
        defer {
            if self.request === request {
                self.request = nil
                selection = nil
                if choice == nil, resume == nil { outgoing = nil }
            }
        }
        guard current() else { return }
        let index = root.trackers?.identityIndex ?? IdentityIndexModel(
            activeAccounts: { [weak root] in root?.customRowAccounts ?? [] },
            namespace: { [weak root] in root?.viewer.namespace }, onPublish: {},
            isWarmingAllowed: { [weak root] in root?.active == true }, persistenceStore: InMemoryIdentityIndexStore()
        )
        defer { if root.trackers?.identityIndex !== index { index.reset() } }
        do {
            let matches = try await index.resolveMediaLink(request.link, accounts: accounts, scope: scope)
                .filter { scope.allows(accountID: $0.sourceAccountID, libraryID: $0.libraryID) }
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
            let playback: Playback?
            if request.link.videoAction == .addToWatchlist || request.link.videoAction == .removeFromWatchlist {
                let target = try await owner.heroWatchlistItem(item)
                guard current(), target.id == item.id, target.kind == item.kind,
                      target.sourceAccountID == id, owner.canToggleFavorite(target),
                      scope.allows(accountID: id, libraryID: target.libraryID ?? item.libraryID) else {
                    throw AppError.accessRestricted
                }
                if target.isFavorite != (request.link.videoAction == .addToWatchlist) {
                    try await owner.toggle(target, favorite: true)
                }
                return
            } else if request.link.videoAction == .trailer {
                let settings = root.viewer.heroBackground
                guard settings.settings.trailerSources.allowsServerTrailers,
                      !session.spoilers.shouldHideText(for: item) else { throw AppError.accessRestricted }
                let extras = try await owner.provider.extras(for: item.id)
                guard current(), !session.spoilers.shouldHideText(for: item) else { return }
                let trailers = MediaExtra.ordered(extras).filter { $0.kind == .trailer }.map(\.playbackItem)
                guard let trailer = trailers.first(where: {
                    settings.settings.trailerSources.allows($0) && $0.sourceAccountID.map { $0 == id } != false &&
                        scope.allows(accountID: id, libraryID: $0.libraryID ?? item.libraryID) &&
                        ($0.youTubeTrailerWatchURL != nil || ($0.locallyValidatedPlayableSource && !$0.opensExternalSource))
                }) else { throw AppError.notFound }
                if let url = trailer.youTubeTrailerWatchURL {
                    guard NSWorkspace.shared.open(url) else { throw AppError.notFound }
                    return
                }
                playback = Playback(request: request, item: trailer.taggingSource(id), version: nil)
            } else if request.link.play {
                let target = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: item, provider: owner.provider, scope: scope)
                guard current() else { return }
                guard target.sourceAccountID == id, !target.opensExternalSource else { throw AppError.notFound }
                let version = request.link.specifiesVersion ? target.versions.first : nil
                if request.link.specifiesVersion {
                    guard let version, !version.isExternalSource, version.playbackMediaSourceID == target.selectedVersionID,
                          version.sourceAccountID.map({ $0 == id }) != false,
                          version.sourceItemID.map({ $0 == target.id }) != false else { throw AppError.notFound }
                }
                playback = Playback(request: request, item: target.pinningMediaLinkSource(id), version: version)
            } else {
                playback = nil
            }
            // A missing, ambiguous or stale link must not interrupt the current video.
            // closePlayer stops the decoder now; session.play orders the next start after its final report.
            if session.player?.isMusic == false {
                session.closePlayer()
                outgoing = nil
            }
            open(item)
            guard let playback, self.request === request, authorized(playback, in: session),
                  session.linkContext.ready, outgoing === session.player else { return }
            let settings = root.playback.settings
            if !playback.item.isTrailer, playback.item.effectiveDiscPlayback(default: settings.discPlayback) != .openMenu,
               settings.shouldAskBeforeResuming(at: playback.item.resumePosition) {
                resume = playback
            } else {
                start(playback, restart: false, in: session)
            }
        } catch {
            if current(), !(error is CancellationError), (error as? AppError) != .cancelled {
                session.failure = "Title unavailable"
            }
        }
    }
}

/// Present above the video, not in the disabled browser underneath it.
struct MacMediaLinkPresentation: View {
    let session: MacSession

    var body: some View {
        let links = session.mediaLinks
        let request = links.request
        let choice = links.choice
        let resume = links.resume
        ZStack {
            if let request {
                VStack {
                    ProgressView()
                    Button("Cancel") {
                        if links.request === request { links.cancel() }
                    }.keyboardShortcut(.cancelAction)
                }
                .padding(20).background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .onChange(of: session.player.map(ObjectIdentifier.init)) { links.update(in: session) }
        .sheet(item: Binding(get: { choice }, set: { value in
            if value == nil, let choice, links.choice?.id == choice.id { links.cancel() }
        })) { choice in
            VStack(alignment: .leading) {
                Text("Choose a title").font(.headline)
                List(choice.items, id: \.stablePresentationID) { item in
                    Button {
                        links.select(item, from: choice)
                    } label: {
                        HStack {
                            Text(verbatim: item.title)
                            if let kind = item.kind.mediaLinkChoiceLabel { Text(kind) }
                            if let year = item.productionYear { Text(verbatim: String(year)) }
                            Spacer()
                            if let source = session.library?.source(item.sourceAccountID) {
                                Text(verbatim: source.sourceName)
                            }
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                }
                Button("Cancel") {
                    if links.choice?.id == choice.id { links.cancel() }
                }.keyboardShortcut(.cancelAction)
            }
            .padding().frame(width: 480, height: 320)
        }
        .confirmationDialog(resume?.item.title ?? "", isPresented: Binding(get: { resume != nil }, set: { shown in
            if !shown, let resume, links.resume?.id == resume.id { links.cancel() }
        }), titleVisibility: .visible, presenting: resume) { playback in
            Button("Resume") { links.choose(playback, restart: false, in: session) }
            Button("Start Over") { links.choose(playback, restart: true, in: session) }
            Button("Cancel", role: .cancel) {}
        }
    }
}
#endif
