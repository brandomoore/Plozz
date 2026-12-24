#if os(macOS)
import CoreModels
import HomeBrowseKit
import HomeWidgetRuntime
import ImageIO
import SharedRendering
import SwiftUI
import UniformTypeIdentifiers

extension MacSession {
    var homeWidgetScope: String? {
        guard homeWidgets.store != nil, !offlineMode, !OfflineMode.shared.isEnabled, !switchingProfile,
              !needsSetup, !choosingServer, !importing,
              let profile = activeProfile, !profile.isKids, !profile.showsPINLock,
              let root = library, !root.unavailableSource, !root.feeds.accessDenied,
              authorizesLinks(to: root) else { return nil }
        let owners = [root] + root.additional
        guard Set(owners.map(\.account.id)) == Set(accounts.map(\.id)),
              owners.allSatisfy({ owner in
                  guard owner.viewer === root.viewer, owner === root || owner.authorized else { return false }
                  guard let user = owner.plexGrant?.user else { return true }
                  return user.pinRequirementVerified == true && !user.requiresPIN && !user.isRestricted
              }) else { return nil }
        let requests = root.releaseRequests
        let sources = UpcomingFeedLoader.scopeKey(
            profileID: profile.id, accounts: owners.map(\.resolvedAccount), requestIdentity: requests?.identity ?? .admin,
            connectionRevision: nil, language: "", regionCode: nil, requestServerURL: requests?.serverURL
        )
        return HomeWidgetPublisher.scope(identity: profile.id, requestScope: sources, visibility: root.home.visibility,
                                         spoilers: spoilers, tracker: root.playback.trackerWatchHistory.exportScope,
                                         hiddenTitles: root.upcoming.hiddenTitles(for: root.viewer.namespace))
    }

    func widgetInput(in root: MacLibrary, scope: String) -> HomeWidgetPublisher.Input {
        let visibility = root.home.visibility
        let model = root.upcoming
        var upcoming: [UpcomingRelease]?
        if visibility.isGlobalRowEnabled(.upcoming), let confirmed = model.confirmedReleases, !model.isLoading,
           model.scopeKey == root.releaseScope {
            let episodes = visibility.isGlobalRowEnabled(.continueWatching) ? root.continuing : []
            upcoming = UpcomingHomeReleases(model.excludingDroppedShows(confirmed), hiddenTitles: model.hiddenTitles,
                                            continuingEpisodes: episodes)
                .releases(including: visibility.upcomingCategories(for: .global(.upcoming)))
        }
        let dropped = DroppedShowsModel.shared
        let watching = root.feeds.confirmedWatching(in: root).map { items in
            dropped.hasDroppedShows ? items.filter { !dropped.isDropped($0) } : items
        }
        return .init(scope: scope, watching: watching, upcoming: upcoming,
                     language: (root.viewer.appLanguage.locale ?? .current).identifier, visibility: visibility)
    }

    func publishWidgets(_ input: HomeWidgetPublisher.Input, in root: MacLibrary) async {
        guard library === root, homeWidgetScope == input.scope else { return }
        let owners = ([root] + root.additional).map { ($0.account.id, $0.resolvedAccount.account.mediaLinkSourceID) }
        let artwork = MacWidgetArtwork(root: root)
        await homeWidgets.publish(input, currentScope: {
            self.library === root ? self.homeWidgetScope : nil
        }) { fetch in
            let context = HomeWidgetCards.Context(
                linkOwners: Dictionary(uniqueKeysWithValues: owners), visibility: root.home.visibility,
                spoilers: self.spoilers, artwork: root.viewer.cards.artwork, metadata: self.metadata.enrichmentConfig,
                locale: root.viewer.appLanguage.locale ?? .current, allowsArtworkFetch: fetch
            )
            return await HomeWidgetCards.make(watching: input.watching ?? [], upcoming: input.upcoming ?? [],
                                              context: context) { refs, fetch in
                await artwork.thumbnail(refs, fetch)
            } wordmark: { item, background in
                await artwork.wordmark(item, background)
            }
        }
    }
}

/// Observe Home separately from the browser so artwork and progress updates don't rebuild its navigation stacks.
struct MacWidgetPublication: View {
    let session: MacSession
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let scope = session.homeWidgetScope
        let root = session.library
        // Derive the task ID from the viewer, not the grant written by onChange.
        // A transient nil between scopes can drop the replacement task in the same frame.
        let input: HomeWidgetPublisher.Input? = if let scope, let root {
            session.widgetInput(in: root, scope: scope)
        } else { nil }
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .onChange(of: scope, initial: true) {
                // A cold widget tap can arrive before the synchronous session restore.
                if session.store != nil { session.homeWidgets.authorize(scope) }
            }
            .onChange(of: phase) {
                if phase == .active, session.store != nil { session.homeWidgets.authorize(session.homeWidgetScope) }
            }
            .task(id: input, priority: .utility) {
                guard let input, let root else { return }
                await session.publishWidgets(input, in: root)
            }
    }
}

private struct MacWidgetArtwork: Sendable {
    let root: MacLibrary

    func thumbnail(_ references: [ArtworkReference], _ fetch: Bool) async -> (reference: ArtworkReference, data: Data)? {
        if let (reference, image) = await cached(references), let data = encode(image) { return (reference, data) }
        guard fetch, !OfflineMode.shared.isEnabled else { return nil }
        for reference in references.prefix(3) {
            guard !Task.isCancelled, !OfflineMode.shared.isEnabled else { return nil }
            if case .remote(let url) = reference, url.isFileURL { continue }
            if let image = try? await root.artwork.image(reference: reference, maxPixels: 320, library: root),
               let data = encode(image) { return (reference, data) }
        }
        return nil
    }

    func wordmark(_ item: MediaItem, _ background: ArtworkReference) async -> Data? {
        guard !item.isPersonalVideo, !item.titleBearingArtwork.contains(background),
              let (_, image) = await cached(item.artworkReferences(for: .logo)) else { return nil }
        return encode(image, logo: true)
    }

    @MainActor private func cached(_ references: [ArtworkReference]) -> (ArtworkReference, CGImage)? {
        for ref in references {
            for size in [320, 560] {
                if let image = root.artwork.cachedBitmap(ref, maxPixels: size, blurred: false) { return (ref, image) }
            }
        }
        return nil
    }

    private func encode(_ image: CGImage, logo: Bool = false) -> Data? {
        guard !Task.isCancelled else { return nil }
        let scale = min(1, (logo ? 240.0 : 320.0) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        let alpha: CGImageAlphaInfo = logo ? .premultipliedLast : .noneSkipLast
        let bytes = NSMutableData()
        let type: UTType = logo ? .png : .jpeg
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue),
              let destination = CGImageDestinationCreateWithData(bytes, type.identifier as CFString, 1, nil) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let bitmap = context.makeImage() else { return nil }
        CGImageDestinationAddImage(destination, bitmap, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(destination), bytes.length <= (logo ? 32 : 64) * 1_024 else { return nil }
        return bytes as Data
    }
}
#endif
