import Foundation
import CoreModels
import Observation
import OSLog
#if os(tvOS)
import TVServices
#endif

public enum TopShelfPublisher {
    public typealias ArtworkResolver = @MainActor @Sendable (MediaItem) async -> Data?
    public typealias MetadataResolver = @MainActor @Sendable (MediaItem) async throws -> MediaItem

    @MainActor
    public static func revoke() {
        TopShelfStore.bindFiles(legacyOwner: nil)?.revoke()
        notifyChange()
    }

    @MainActor
    fileprivate static func notifyChange() {
        #if os(tvOS)
        TVTopShelfContentProvider.topShelfContentDidChange()
        #endif
    }

    /// Resolve section titles in the app because the extension cannot read the app’s catalog or
    /// its language override.
    @MainActor
    public static func publish(
        for homeScope: String, publication: TopShelfPublication,
        continueWatching: [MediaItem],
        latest: [MediaItem],
        locale: Locale? = nil,
        spoilerSettings: SpoilerSettings = .default,
        showsContentRatings: Bool = true,
        resolveMetadata: MetadataResolver? = nil,
        resolveArtwork: ArtworkResolver? = nil,
        resolveBackdrop: ArtworkResolver? = nil
    ) async {
        await publication.publish(for: homeScope) { settings, accountIDs in
            let authorized: (MediaItem) -> Bool = { $0.sourceAccountID.map(accountIDs.contains) == true }
            return await makeSnapshot(
                continueWatching: continueWatching.filter(authorized), latest: latest.filter(authorized),
                settings: settings,
                locale: locale, spoilerSettings: spoilerSettings,
                showsContentRatings: showsContentRatings,
                resolveMetadata: resolveMetadata,
                resolveArtwork: resolveArtwork, resolveBackdrop: resolveBackdrop
            )
        }
    }

    static func makeSnapshot(
        continueWatching: [MediaItem],
        latest: [MediaItem],
        settings: TopShelfSettings = .default,
        locale: Locale? = nil,
        spoilerSettings: SpoilerSettings = .default,
        showsContentRatings: Bool = true,
        resolveMetadata: MetadataResolver? = nil,
        resolveArtwork: ArtworkResolver? = nil,
        resolveBackdrop: ArtworkResolver? = nil
    ) async -> TopShelfSnapshot? {
        guard !Task.isCancelled else { return nil }
        guard settings.isEnabled else { return TopShelfSnapshot(sections: []) }
        var sections: [TopShelfSnapshot.Section] = []
        let resumeItems = Array(continueWatching.prefix(settings.continueWatchingItems))
        let recentItems = Array(latest.prefix(settings.recentlyAddedItems))
        var metadata: [String: MediaItem] = [:]
        if settings.usesFullScreen, let resolveMetadata {
            var attempted = Set<String>()
            for item in resumeItems + recentItems {
                guard !Task.isCancelled else { return nil }
                let key = TopShelfSnapshot.Item(id: item.id, accountID: item.sourceAccountID, title: item.title)
                    .shelfIdentifier
                guard attempted.insert(key).inserted else { continue }
                do {
                    let detail = try await resolveMetadata(item)
                    guard !Task.isCancelled else { return nil }
                    guard detail.id == item.id, detail.sourceAccountID == item.sourceAccountID else {
                        throw AppError.invalidResponse
                    }
                    metadata[key] = detail
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError),
                          (error as? AppError) != .cancelled else { return nil }
                    Logger(subsystem: "com.plozz.app", category: "top-shelf")
                        .warning("Full-screen metadata unavailable; retaining the Home item's known information.")
                }
            }
        }

        let resume = await items(
            from: resumeItems,
            compositeProgress: true, usesFullScreen: settings.usesFullScreen,
            spoilerSettings: spoilerSettings, locale: locale, metadata: metadata,
            showsContentRatings: showsContentRatings,
            resolveArtwork: resolveArtwork, resolveBackdrop: resolveBackdrop
        )
        if !resume.isEmpty {
            sections.append(.init(id: "continue",
                                  title: resolved("Continue Watching", locale),
                                  items: resume))
        }

        let recent = await items(
            from: recentItems, usesFullScreen: settings.usesFullScreen,
            spoilerSettings: spoilerSettings, locale: locale, metadata: metadata,
            showsContentRatings: showsContentRatings,
            resolveArtwork: resolveArtwork, resolveBackdrop: resolveBackdrop
        )
        if !recent.isEmpty {
            sections.append(.init(id: "latest",
                                  title: resolved("Recently Added", locale),
                                  items: recent))
        }

        guard !Task.isCancelled else { return nil }
        return TopShelfSnapshot(usesFullScreen: settings.usesFullScreen, sections: sections)
    }

    static func resumeChipText(for item: MediaItem) -> String? {  // l10n:content — composed from server metadata + a formatted duration
        var parts: [String] = []
        if item.kind == .episode, let episodeLabel = item.subtitle {
            parts.append(episodeLabel)
        }
        if let remaining = item.resumeRemainingText {
            parts.append(remaining)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    /// If the profile’s artwork resolver fails, use a placeholder rather than bypass its policy
    /// with another source.
    private static func items(
        from media: [MediaItem],
        compositeProgress: Bool = false,
        usesFullScreen: Bool,
        spoilerSettings: SpoilerSettings,
        locale: Locale?,
        metadata: [String: MediaItem],
        showsContentRatings: Bool,
        resolveArtwork: ArtworkResolver? = nil,
        resolveBackdrop: ArtworkResolver? = nil
    ) async -> [TopShelfSnapshot.Item] {
        var result: [TopShelfSnapshot.Item] = []
        result.reserveCapacity(media.count)

        for item in media {
            guard !Task.isCancelled else { return [] }
            let artworkID = TopShelfSnapshot.Item(
                id: item.id,
                accountID: item.sourceAccountID,
                title: item.title
            ).shelfIdentifier
            let posterURL = Self.posterArtworkURL(for: item)
            let progress = compositeProgress ? item.playedPercentage : nil
            var imageURL: URL?

            if usesFullScreen {
                if let resolveBackdrop {
                    let data = await resolveBackdrop(item)
                    guard !Task.isCancelled else { return [] }
                    imageURL = TopShelfBackdropComposer.imageURL(data: data)
                } else {
                    imageURL = item.kind == .episode
                        ? item.fallbackArtworkURL : item.heroBackdropURL ?? item.backdropURL
                    if imageURL == nil { imageURL = TopShelfBackdropComposer.imageURL(data: nil) }
                }
            } else if let resolveArtwork {
                if let data = await resolveArtwork(item), !Task.isCancelled {
                    imageURL = TopShelfPosterComposer.selectedPosterURL(
                        id: artworkID, data: data, progress: progress,
                        chip: compositeProgress ? resumeChipText(for: item) : nil
                    )
                }
            } else if let poster = posterURL {
                if let progress,
                   let composited = await TopShelfPosterComposer.compositedPosterURL(
                       id: artworkID,
                       posterURL: poster,
                       progress: progress,
                       chip: resumeChipText(for: item)
                   ) {
                    imageURL = composited
                }
                if imageURL == nil {
                    imageURL = poster
                }
            }
            if !usesFullScreen, imageURL == nil, !Task.isCancelled {
                imageURL = TopShelfPosterComposer.placeholderPosterURL(
                    id: artworkID, title: item.title, progress: progress
                )
            }

            var snapshot = TopShelfSnapshot.Item(
                id: item.id, accountID: item.sourceAccountID, title: item.title,
                subtitle: item.subtitle, imageURL: imageURL, playbackProgress: item.playedPercentage
            )
            if usesFullScreen {
                TopShelfMetadata.apply(
                    to: &snapshot, item: item, details: metadata[artworkID],
                    spoilerSettings: spoilerSettings, locale: locale, showsContentRatings: showsContentRatings
                )
            }
            result.append(snapshot)
        }

        return result
    }

    private static func posterArtworkURL(for item: MediaItem) -> URL? {
        if item.kind == .episode {
            return item.seriesPosterURL ?? item.posterURL ?? item.fallbackArtworkURL
        }
        return item.posterURL ?? item.fallbackArtworkURL
    }

    static func resolved(_ resource: LocalizedStringResource, _ locale: Locale?) -> String {
        var resource = resource
        if let locale { resource.locale = locale }
        return String(localized: resource)   // l10n:content — deliberately resolved here: the value is written to an App Group file the Top Shelf extension reads in another process
    }
}

@MainActor
@Observable
public final class TopShelfPublication {
    public struct Viewer: Equatable, Sendable {
        public let homeScope: String
        public let accountIDs: Set<String>

        public init(homeScope: String, accountIDs: Set<String>) {
            self.homeScope = homeScope
            self.accountIDs = accountIDs
        }
    }

    public private(set) var authorizationID: UUID?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var authorizedViewer: Viewer?
    @ObservationIgnored private var settledOwner: Data?
    @ObservationIgnored private var pendingDisplay: (previous: TopShelfSnapshot?, settings: TopShelfSettings)?
    @ObservationIgnored private var lastRetainedOwners: Set<Data>?
    private let displayOwner: @MainActor () -> Data?
    private let retainedOwners: @MainActor () -> Set<Data>?
    private let viewer: @MainActor () -> Viewer?
    private let settings: @MainActor () -> TopShelfSettings
    @ObservationIgnored private var files: TopShelfStore.SnapshotFiles?
    private let bindFiles: ((Data?) -> TopShelfStore.SnapshotFiles?)?
    private let notifyChange: @MainActor () -> Void

    public convenience init(displayOwner: @escaping @MainActor () -> Data?, retainedOwners: @escaping @MainActor () -> Set<Data>?,
                            viewer: @escaping @MainActor () -> Viewer?) {
        self.init(displayOwner: displayOwner, retainedOwners: retainedOwners, viewer: viewer, settings: { TopShelfSettingsModel.shared.settings },
                  files: TopShelfStore.files, bindFiles: TopShelfStore.bindFiles,
                  notifyChange: TopShelfPublisher.notifyChange)
    }

    init(displayOwner: @escaping @MainActor () -> Data?, retainedOwners: @escaping @MainActor () -> Set<Data>? = { nil },
         viewer: @escaping @MainActor () -> Viewer?,
         settings: @escaping @MainActor () -> TopShelfSettings, files: TopShelfStore.SnapshotFiles?,
         bindFiles: ((Data?) -> TopShelfStore.SnapshotFiles?)? = nil,
         notifyChange: @escaping @MainActor () -> Void) {
        self.displayOwner = displayOwner
        self.retainedOwners = retainedOwners
        self.viewer = viewer
        self.settings = settings
        self.files = files
        self.bindFiles = bindFiles
        self.notifyChange = notifyChange
    }

    public func start() {
        guard !started else { return }
        started = true
        observeDisplay(previous: files?.load())
        observeWriter()
    }

    /// Commit the selection before leaving the app because tvOS can suspend it before
    /// Observation’s next main-actor turn.
    public func prepareForHomeScreen() {
        guard started else { return }
        if pendingDisplay != nil { finishDisplayChange() }
        else { notifyChange() }
    }

    private func finishDisplayChange() {
        guard let pendingDisplay else { return }
        self.pendingDisplay = nil
        observeDisplay(previous: pendingDisplay.previous, suspendedSettings: pendingDisplay.settings)
    }

    private func observeDisplay(previous: TopShelfSnapshot?, suspendedSettings: TopShelfSettings? = nil) {
        let (preferences, owner, inventory) = withObservationTracking {
            let preferences = settings()
            return (preferences, preferences.isEnabled ? displayOwner() : nil, preferences.isEnabled ? retainedOwners() : nil)
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingDisplay = (self.files?.load(), self.settings())
                self.settledOwner = nil
                self.authorizationID = nil
                self.files?.suspendDisplay()
                Task { @MainActor [weak self] in self?.finishDisplayChange() }
            }
        }
        settledOwner = owner
        if files == nil, !preferences.isEnabled || owner != nil {
            files = bindFiles?(preferences.isEnabled ? owner : nil)
        }
        if !preferences.isEnabled || (suspendedSettings != nil && suspendedSettings != preferences) {
            files?.revoke()
            notifyChange()
        } else if let owner, previous?.displayOwner == owner, let previous {
            if suspendedSettings != nil || files?.cached(for: owner) == nil { save(previous) }
        } else if let owner, var returning = files?.cached(for: owner) {
            if previous != nil && suspendedSettings == nil { files?.suspendDisplay() }
            returning.authorizationID = UUID()
            save(returning)
        } else {
            files?.suspendDisplay()
            notifyChange()
        }
        if let inventory, inventory != lastRetainedOwners {
            files?.retainViewers(inventory)
        }
        lastRetainedOwners = inventory
        renewWriter()
    }

    private func observeWriter() {
        authorizedViewer = withObservationTracking {
            settings().isEnabled ? viewer() : nil
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.authorizedViewer = nil
                self.authorizationID = nil
                Task { @MainActor in self.observeWriter() }
            }
        }
        renewWriter()
    }

    private func renewWriter() {
        authorizationID = settledOwner != nil && authorizedViewer != nil ? UUID() : nil
    }

    private func currentViewer() -> Viewer? {
        guard let authorizedViewer else { return nil }
        guard settings().isEnabled, settledOwner != nil, settledOwner == displayOwner(),
              viewer() == authorizedViewer else { return nil }
        return authorizedViewer
    }

    private func save(_ snapshot: TopShelfSnapshot) {
        guard let files else { return }
        do { try files.save(snapshot) }
        catch {
            Logger(subsystem: "com.plozz.app", category: "top-shelf")
                .error("Unable to publish the authorized Top Shelf snapshot.")
        }
        notifyChange()
    }

    func publish(for homeScope: String, makeSnapshot: (TopShelfSettings, Set<String>) async -> TopShelfSnapshot?) async {
        guard !Task.isCancelled, let authorization = authorizationID, let displayOwner = settledOwner,
              let owner = currentViewer(), owner.homeScope == homeScope else { return }
        if files == nil { files = bindFiles?(displayOwner) }
        guard let files else { return }
        let preferences = settings()
        generation = UUID()
        let currentGeneration = generation
        guard var snapshot = await TopShelfStore.$publicationArtworkDirectory.withValue(
            files.artworkDirectory(for: displayOwner), operation: {
                await makeSnapshot(preferences, owner.accountIDs)
            }),
              currentGeneration == generation, authorization == authorizationID,
              !Task.isCancelled, currentViewer() == owner, settings() == preferences else { return }
        snapshot.authorizationID = authorization
        snapshot.displayOwner = displayOwner
        save(snapshot)
    }
}
