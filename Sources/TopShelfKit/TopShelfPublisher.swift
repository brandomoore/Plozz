import Foundation
import CoreModels
import Observation
import OSLog
#if os(tvOS)
import TVServices
#endif

/// Maps the app's domain models onto a `TopShelfSnapshot` and publishes it to
/// the shared App Group container for the Top Shelf extension to render.
///
/// This file imports `CoreModels`, so it is compiled **only** into the app (via
/// the `TopShelfKit` package). The extension compiles the snapshot, store and
/// native content builder directly, keeping `CoreModels` out of its memory budget.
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

    /// Builds and saves a snapshot from the Home screen's two playable rows.
    ///
    /// Continue-Watching items that are mid-playback get a poster with the resume
    /// bar composited into the artwork (posters can't show the native Top Shelf
    /// progress bar — see `TopShelfPosterComposer`). The app resolves each image
    /// using the active profile's policy before exporting it. Empty rows are dropped; if nothing is playable the
    /// authorized snapshot can still be empty. Signing out separately revokes
    /// access even if Home never publishes again. Stale art is pruned each publish.
    /// - Parameter locale: the language the APP is currently showing. The Top
    ///   Shelf extension is a separate process with its own bundle, so it can
    ///   neither read the app's catalog nor know about an in-app language
    ///   override — resolving there would silently fall back to the system
    ///   language and disagree with the app. So the app resolves the section
    ///   titles here and stores finished text; the extension only renders.
    ///   Eager resolution is correct in this one case precisely because the
    ///   value crosses a process boundary.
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

    /// What a half-watched card says beside its progress bar: which episode, and
    /// how much is left — `S1 · E1 · 21m left`.
    ///
    /// A shelf of part-watched titles otherwise shows a name and a picture and
    /// leaves the viewer to remember the rest. Both halves come straight from the
    /// same values the in-app card uses, so the two cannot drift into describing
    /// the same title differently.
    ///
    /// Either half may be missing — a movie has no episode numbering, and a title
    /// whose runtime the server never reported has no remaining time — so this
    /// joins whatever is available and returns `nil` rather than an empty chip.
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

    /// Maps domain items onto snapshot items. When `compositeProgress` is set, a
    /// mid-playback item's poster has the progress bar burned in. A failed
    /// explicit resolver uses a placeholder, never an unapproved source.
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
            // Composited artwork is cached by this id. A bare item id is unique only
            // within one server (Plex ratingKeys are small per-server integers), so
            // two accounts would otherwise overwrite each other's poster files and a
            // card could show the wrong title's art with the wrong resume bar.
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
                // No vertical artwork anywhere: render a neutral title-card
                // placeholder (with the resume bar burned in when mid-playback)
                // instead of leaving a blank card or a zoomed backdrop.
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

    /// Picks true **vertical poster** art (2:3) for the shelf card, mirroring
    /// `PosterCardView.artworkCandidates(for: .poster)`: an episode uses its
    /// *series* poster (never its own 16:9 still), then its own poster, then the
    /// spoiler-safe parent fallback. A 16:9 backdrop is deliberately *not* a
    /// candidate — stretching it into a poster frame is what made some cards look
    /// massively zoomed. May be `nil` when the item has no vertical art at all.
    private static func posterArtworkURL(for item: MediaItem) -> URL? {
        if item.kind == .episode {
            return item.seriesPosterURL ?? item.posterURL ?? item.fallbackArtworkURL
        }
        return item.posterURL ?? item.fallbackArtworkURL
    }

    /// Resolves a section title against the app's current language. `nil` means
    /// "follow the system", which is what `LocalizedStringResource` already does.
    static func resolved(_ resource: LocalizedStringResource, _ locale: Locale?) -> String {
        var resource = resource
        if let locale { resource.locale = locale }
        return String(localized: resource)   // l10n:content — deliberately resolved here: the value is written to an App Group file the Top Shelf extension reads in another process
    }
}

/// One app-side authority, independent of whether Home or Settings is mounted.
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

    /// The app can be suspended before Observation's next main-actor turn.
    /// Commit the actual selection and invalidate tvOS's cached presentation
    /// when handing the screen back, even if Home isn't mounted.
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
            // Observation is leading-edge. Hide before a possible identity change;
            // an unrelated account/profile edit can restore the same verified cards.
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
            // Migrate an already-authorized shelf from the single-snapshot format.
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
