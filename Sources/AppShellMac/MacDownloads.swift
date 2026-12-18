#if os(macOS)
import CoreModels
import CoreNetworking
import CoreSecureStore
import CryptoKit
import EnginePlozzigenMac
import MediaDownloads
import SharedRendering
import SwiftUI
import Synchronization

@MainActor @Observable
final class MacDownloads {
    let registry: DownloadedMediaRegistry
    let queue: DownloadQueue
    private let resolver: RegistryOfflinePlaybackResolver
    private let offline: OfflineMediaProvider
    private let observer = NWPathDownloadNetworkObserver()
    private weak var library: MacLibrary?
    private(set) var records: [DownloadedMediaRecord] = []
    var failure: LocalizedStringResource?

    init(library: MacLibrary, profileID: String, store: DurableLocalStateStore,
         storageOverride: (any DownloadStorageLocating)? = nil) throws {
        self.library = library
        let account = library.account
        let identity = try JSONEncoder().encode([profileID, account.id, account.userID])
        let scope = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        let storage = storageOverride ?? PlatformDownloadStorageLocator(subdirectory: "PlozzDownloads/\(scope)")
        registry = DownloadedMediaRegistry(store: try DurableDownloadedMediaStore(store: store, profileID: scope))
        resolver = RegistryOfflinePlaybackResolver(registry: registry, storage: storage)
        offline = OfflineMediaProvider(
            account: account, registry: registry, storage: storage, sourceUserID: account.userID,
            trackerWatchHistory: library.playback.trackerWatchHistory
        ) { [weak library] in
            guard await library?.authorized == true else { throw AppError.accessRestricted }
        }
        queue = DownloadQueue(registry: registry, storage: storage, engine: MacOriginalTransfer(library: library),
                              observer: observer, maxAttempts: 1)
    }

    func observe() async {
        let events = await registry.events()
        records = await registry.all()
        await queue.resumeInterrupted()
        async let network: Void = watchNetwork()
        for await event in events {
            if Task.isCancelled { break }
            switch event {
            case .item, .removed: records = await registry.all()
            default: break
            }
        }
        await network
    }

    private func watchNetwork() async {
        for await conditions in observer.updates() {
            if Task.isCancelled { break }
            await queue.networkConditionsDidChange(conditions)
        }
    }

    func retire() {
        library = nil
        Task { [queue] in await queue.suspendScheduling() }
    }

    func save(_ item: MediaItem, version: MediaVersion?) async {
        guard let library else { return }
        let account = library.account
        do {
            guard library.authorized, [.movie, .episode].contains(item.kind),
                  item.locallyValidatedPlayableSource, !item.opensExternalSource, !item.isMetadataOnlyEpisode,
                  item.sourceAccountID == nil || item.sourceAccountID == account.id,
                  version?.sourceAccountID == nil || version?.sourceAccountID == account.id,
                  version?.isExternalSource != true,
                  let identity = DownloadMediaIdentity.primary(for: item.taggingSource(account.id)) else {
                throw AppError.accessRestricted
            }
            let source = ManagedHTTPDownloadSource(provider: library.provider.kind, accountID: account.id,
                                                   itemID: version?.sourceItemID ?? item.id, mediaSourceID: version?.playbackMediaSourceID)
            var snapshot = PinnedMediaSnapshot(item: item.taggingSource(account.id), sourceUserID: account.userID)
            snapshot.sourceItemID = source.itemID
            try await queue.enqueue(.managedHTTP(identity: identity, source: source, snapshot: snapshot,
                                                  versionID: version?.id, versionLabel: version?.displayLabel,
                                                  expectedBytes: version?.sizeBytes, fileExtension: version?.container))
        } catch { if !Task.isCancelled { failure = "Couldn’t start the download." } }
    }

    func play(_ record: DownloadedMediaRecord, session: MacSession) async {
        guard let current = await registry.record(forKey: record.identityKey), current.status == .completed,
              current.snapshot.sourceItemID == record.snapshot.sourceItemID, !Task.isCancelled,
              let library, session.library === library, library.authorizes(current),
              let url = resolver.localPlaybackURL(for: current) else {
            failure = "This download is unavailable. Download it again."
            return
        }
        do {
            guard let id = current.snapshot.sourceItemID else { throw AppError.invalidResponse }
            var request = try await offline.playbackInfo(for: id, mediaSourceID: current.versionID, forceTranscode: false)
            try Task.checkCancellation()
            guard session.library === library, library.authorizes(current), url.isFileURL, request.streamURL == url else {
                throw AppError.accessRestricted
            }
            request.startPosition = library.playback.settings.resumeRewindInterval.applied(to: request.startPosition)
            session.open(url, title: request.item.title, offline: (request, offline))
        } catch {
            if !Task.isCancelled { failure = "This download is unavailable. Download it again." }
        }
    }

    func remove(_ record: DownloadedMediaRecord) async {
        do { try await queue.cancelAndRemove(identityKey: record.identityKey) }
        catch { failure = "Couldn’t remove the download." }
    }
}

extension MacLibrary {
    func authorizes(_ record: DownloadedMediaRecord) -> Bool {
        authorized && record.snapshot.sourceUserID == account.userID && record.snapshot.sourceAccountID == account.id
            && record.managedHTTPSource?.accountID == account.id && record.managedHTTPSource?.provider == provider.kind
            && record.managedHTTPSource?.itemID == record.snapshot.sourceItemID
    }

    func originalURL(_ record: DownloadedMediaRecord) async throws -> URL {
        guard authorizes(record), let source = record.managedHTTPSource, source.quality == .original else {
            throw AppError.accessRestricted
        }
        let request = try await provider.playbackInfo(for: source.itemID, mediaSourceID: source.mediaSourceID, forceTranscode: false)
        await MacPlaybackRequest.video(request).release(on: provider)
        try Task.checkCancellation()
        guard authorizes(record), case .authenticatedHTTP(let locator) = request.downloadableOriginalSource,
              locator.deliveryMode == .directFile, locator.accountID == account.id, locator.itemID == source.itemID,
              source.mediaSourceID == nil || locator.mediaSourceID == source.mediaSourceID else {
            throw MediaDownloadError.unsupportedSource
        }
        return try await resolver.resolve(locator)
    }
}

private final class MacOriginalTransfer: MediaDownloadEngine, Sendable {
    @MainActor private weak var library: MacLibrary?

    @MainActor init(library: MacLibrary) { self.library = library }

    func download(record: DownloadedMediaRecord, to destination: URL,
                  onProgress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> Int64 {
        guard let library = await library else { throw AppError.unauthorized }
        let url = try await library.originalURL(record)
        let config = URLSessionConfiguration.ephemeral
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        let delegate = OriginalFileDelegate()
        let client = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { client.invalidateAndCancel() }
        async let updates: Void = delegate.publish(to: onProgress)
        defer { delegate.progress.continuation.finish() }
        let (temporary, response) = try await client.download(for: URLRequest(url: url))
        defer { try? FileManager.default.removeItem(at: temporary) }
        delegate.progress.continuation.finish()
        await updates
        try Task.checkCancellation()
        let bytes = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        guard (response as? HTTPURLResponse)?.statusCode == 200, bytes > 0,
              response.expectedContentLength == bytes, record.totalBytes == nil || record.totalBytes == bytes,
              let mime = response.mimeType, mime.hasPrefix("video/") || mime == "application/octet-stream" || mime == "application/x-matroska",
              await library.authorizes(record) else { throw MediaDownloadError.cannotOpenSource }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
        await onProgress(bytes, bytes)
        return bytes
    }
}

private final class OriginalFileDelegate: NSObject, URLSessionTaskDelegate {
    let progress = AsyncStream.makeStream(of: (Int64, Int64).self, bufferingPolicy: .bufferingNewest(1))
    private let observation = Mutex<NSKeyValueObservation?>(nil)

    func publish(to onProgress: @Sendable (Int64, Int64) async -> Void) async {
        var next = ContinuousClock.now
        for await (bytes, total) in progress.stream where ContinuousClock.now >= next {
            await onProgress(bytes, total)
            next = .now + .milliseconds(250)
        }
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        // Async downloads use a completion handler instead of download delegate callbacks.
        observation.withLock { token in
            token = task.progress.observe(\.completedUnitCount) { [continuation = progress.continuation] value, _ in
                let bytes = value.completedUnitCount
                let total = value.totalUnitCount
                if bytes > 0 && bytes < total { continuation.yield((bytes, total)) }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct MacDownloadLabel {
    let title: String // l10n:content — saved movie or episode name
    let detail: String?

    init(_ record: DownloadedMediaRecord, spoilers: SpoilerSettings) {
        let snapshot = record.snapshot
        let item = MediaItem(id: record.identityKey, title: snapshot.title, kind: snapshot.kind,
                             seasonNumber: snapshot.seasonNumber, episodeNumber: snapshot.episodeNumber,
                             isPlayed: snapshot.isPlayed ?? false)
        let hidden = spoilers.shouldHideText(for: item)
        let series = item.kind == .episode ? snapshot.seriesTitle : nil
        title = series ?? spoilers.title(for: item)
        if hidden {
            detail = series == nil ? nil : item.seasonEpisodeLabel ?? spoilers.title(for: item)
            return
        }
        let episode = series != nil ? item.title : nil
        let parts = [item.seasonEpisodeLabel, episode, record.versionLabel].compactMap { $0 }
        detail = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct MacDownloadsView: View {
    let downloads: MacDownloads
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @State private var removal: DownloadedMediaRecord?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Downloads").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    let bytes = downloads.records.lazy.filter { $0.status == .completed }
                        .reduce(Int64.zero) { $0 + $1.bytesDownloaded }
                    if bytes > 0 {
                        Label {
                            Text(bytes, format: .byteCount(style: .file))
                        } icon: {
                            Image(systemName: "internaldrive")
                        }
                        .foregroundStyle(.secondary)
                        .help("Storage used by completed downloads")
                        .accessibilityLabel("Downloaded: \(bytes, format: .byteCount(style: .file))")
                    }
                }
                if let library = session.library, !library.additional.isEmpty {
                    Text(verbatim: "\(library.account.server.name) · \(library.account.userName)")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if downloads.records.isEmpty {
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text("Downloaded movies and episodes appear here."))
                } else {
                    Divider().padding(.top, DownloadLayout.sectionInset)
                    ForEach(downloads.records) { record in
                        MacDownloadRow(record: record, label: MacDownloadLabel(record, spoilers: session.spoilers)) {
                            Task { await downloads.play(record, session: session) }
                        } pause: {
                            Task { await downloads.queue.pause(identityKey: record.identityKey) }
                        } restart: {
                            Task { await downloads.queue.resume(identityKey: record.identityKey) }
                        } remove: {
                            removal = record
                        }
                    }
                }
            }
            .frame(maxWidth: 1_040)
            .padding(DownloadLayout.pageInset)
            .frame(maxWidth: .infinity)
        }
        .tint(palette.accent)
        .confirmationDialog("Remove this download?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
                            titleVisibility: .visible, presenting: removal) { record in
            Button("Remove", role: .destructive) { Task { await downloads.remove(record) } }
        } message: { record in
            Text(verbatim: MacDownloadLabel(record, spoilers: session.spoilers).summary)
        }
    }
}

private enum DownloadLayout {
    static let pageInset: CGFloat = 28
    static let sectionInset: CGFloat = 20
    static let rowInset: CGFloat = 16
    static let statusSpacing: CGFloat = 6
}

private extension MacDownloadLabel {
    var summary: String { [title, detail].compactMap { $0 }.joined(separator: " · ") }
}

struct MacDownloadRow: View {
    let record: DownloadedMediaRecord
    let label: MacDownloadLabel
    let play: () -> Void
    let pause: () -> Void
    let restart: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: DownloadLayout.rowInset) {
            // Mac originals don't pin artwork. Never request remote images while browsing offline.
            Image(systemName: record.snapshot.kind == .episode ? "tv" : "film")
                .font(.title).foregroundStyle(.secondary)
                .frame(width: 80, height: 56)
                .background(.quaternary, in: CardGeometry.content)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: label.title).font(.headline).lineLimit(2)
                    if let detail = label.detail {
                        Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }.accessibilityElement(children: .combine).help(label.summary)
                MacDownloadStatus(record: record)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                primaryAction.buttonBorderShape(.capsule)
                Button("Remove", systemImage: "trash", action: remove)
                    .buttonBorderShape(.circle)
                    .labelStyle(.iconOnly).help("Remove")
                    .accessibilityLabel("Remove \(label.summary)")
            }
            .buttonStyle(.bordered).controlSize(.large).fixedSize()
        }
        .padding(.vertical, DownloadLayout.rowInset)
        .contentShape(.rect)
        .contextMenu {
            primaryAction
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive, action: remove)
        }
        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
    }

    @ViewBuilder private var primaryAction: some View {
        switch record.status {
        case .completed:
            Button("Play", systemImage: "play.fill", action: play)
                .accessibilityLabel("Play \(label.summary)")
        case .paused, .failed:
            Button("Restart", systemImage: "arrow.clockwise", action: restart)
                .help("Restart from the beginning")
                .accessibilityLabel("Restart \(label.summary)")
        case .queued, .preparing, .downloading:
            Button("Stop", systemImage: "stop.fill", action: pause)
                .help("Stop this download. Restarting downloads the whole file again.")
                .accessibilityLabel("Stop \(label.summary)")
        }
    }
}

private struct MacDownloadStatus: View {
    let record: DownloadedMediaRecord
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DownloadLayout.statusSpacing) {
                    status
                    byteCount
                }
                VStack(alignment: .leading, spacing: DownloadLayout.statusSpacing) {
                    status
                    byteCount
                }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            if record.status == .downloading {
                ProgressView(value: record.fractionCompleted)
                    .progressViewStyle(.linear).controlSize(.small).frame(maxWidth: 260)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: record.status)
    }

    @ViewBuilder private var status: some View {
        switch record.status {
        case .completed:
            Label("Downloaded", systemImage: "checkmark.circle.fill")
        case .paused where record.pauseReason == .networkPolicy:
            Label("Waiting for Wi-Fi", systemImage: "wifi.slash")
        case .paused where record.pauseReason == .manual:
            Label("Stopped", systemImage: "stop.circle")
        case .paused, .failed:
            Label("Download interrupted", systemImage: "exclamationmark.triangle")
        case .queued:
            Label("Queued", systemImage: "clock")
        case .preparing:
            Label("Preparing", systemImage: "hourglass")
        case .downloading:
            HStack(spacing: DownloadLayout.statusSpacing) {
                Label("Downloading", systemImage: "arrow.down.circle")
                if let fraction = record.fractionCompleted {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var byteCount: some View {
        if record.bytesDownloaded > 0 {
            Text(record.bytesDownloaded, format: .byteCount(style: .file)).monospacedDigit()
        }
    }
}
#endif
