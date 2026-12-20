#if os(macOS)
import CoreModels
import CoreSecureStore
import MetadataKit
import ProviderShare
import RatingsService
import SharedRendering
import SwiftUI

/// One decoded-image budget across the active libraries. Lookups and invalidation
/// stay local to each library, even for two accounts using identical URLs.
@MainActor
final class MacArtworkMemory {
    private final class Entry: NSObject {
        let key: NSString
        let image: CGImage
        let cost: Int

        init(key: NSString, image: CGImage, cost: Int) {
            self.key = key
            self.image = image
            self.cost = cost
        }
    }

    private let cache = NSCache<NSString, Entry>()
    // The cache can evict under memory pressure. Never retain its contents for diagnostics.
    private let entries = NSHashTable<Entry>.weakObjects()
    var byteCount: Int {
        entries.allObjects.reduce(0) { total, entry in
            cache.object(forKey: entry.key) === entry ? total + entry.cost : total
        }
    }

    init(limit: Int = CacheBudgetSettings.defaultArtworkCacheBytes) {
        cache.totalCostLimit = limit
    }

    func setLimit(_ limit: Int) {
        cache.totalCostLimit = limit
        // Changing NSCache's limit doesn't guarantee eviction until the next insertion.
        if byteCount > limit { clear() }
    }

    func clear() {
        cache.removeAllObjects()
        entries.removeAllObjects()
    }

    @MainActor
    final class Partition {
        private let prefix = UUID().uuidString + ":"
        private let memory: MacArtworkMemory

        init(_ memory: MacArtworkMemory) {
            self.memory = memory
        }

        func object(forKey key: NSString) -> CGImage? {
            memory.cache.object(forKey: (prefix + (key as String)) as NSString)?.image
        }

        func setObject(_ image: CGImage, forKey key: NSString, cost: Int) {
            guard cost <= memory.cache.totalCostLimit else { return }
            let entry = Entry(key: (prefix + (key as String)) as NSString, image: image, cost: cost)
            memory.entries.add(entry)
            memory.cache.setObject(entry, forKey: entry.key, cost: cost)
        }

        func removeAllObjects(withPrefix keyPrefix: String = "") {
            let match = prefix + keyPrefix
            for entry in memory.entries.allObjects where entry.key.hasPrefix(match) {
                memory.cache.removeObject(forKey: entry.key)
            }
        }
    }
}

/// Household state belongs to the session, not the current profile or Settings window.
@MainActor @Observable
final class MacMetadataRuntime {
    let acceptsOnlineLookups: Bool
    @ObservationIgnored private var ratingServices: [String: any ExternalRatingsProviding] = [:]
    @ObservationIgnored private var ratingPolicy: MetadataProviderSettings?
    @ObservationIgnored private weak var ratingViewer: MacViewer?
    let providers: MetadataProviderSettingsModel
    let cacheBudget: CacheBudgetSettingsModel
    let artworkMemory: MacArtworkMemory
    let artwork: ArtworkRouter
    let details: DetailMetadataResolver
    let shareComposition: ShareMetadataComposition
    let providerRuntime: MetadataProviderRuntime
    let providerConfig: @Sendable () -> MetadataProviderConfig
    private let artworkConfig: @Sendable () -> MetadataProviderConfig
    private let baseline: MetadataEnrichmentConfig
    private let keyStore: TMDBUserKeyStore
    private let validator: @Sendable (String) async -> TMDBKeyValidationResult
    private let diskCache: MetadataDiskCache
    private let initialBudget: Task<Void, Never>
    private(set) var credentialRevision = 0
    weak var catalog: ShareCatalogCoordinator?

    static func live(defaults: UserDefaults = .standard) -> MacMetadataRuntime {
        MacMetadataRuntime(defaults: defaults, secureStore: KeychainStore(service: "com.plozz.app.household"),
                           diskCache: .shared, providerBaseline: .resolved(), acceptsOnlineLookups: true,
                           validator: { await TMDBKeyValidator().validate($0) })
    }

    init(defaults: UserDefaults, secureStore: any SecureStoring = InMemorySecureStore(),
         diskCache: MetadataDiskCache = MetadataDiskCache(directory: nil),
         baseline: MetadataEnrichmentConfig = .resolved(),
         providerBaseline: MetadataProviderConfig = .init(tmdb: .disabled),
         acceptsOnlineLookups: Bool = false,
         validator: @escaping @Sendable (String) async -> TMDBKeyValidationResult = { _ in .unreachable }) {
        self.acceptsOnlineLookups = acceptsOnlineLookups
        let store = MetadataProviderSettingsStore(defaults: defaults)
        let keys = TMDBUserKeyStore(secureStore: secureStore)
        let runtime = MetadataProviderRuntime.makeDefault()
        let config: @Sendable () -> MetadataEnrichmentConfig = { baseline.merged(withUserOverrides: store.load()) }
        let access: @Sendable () -> MetadataProviderConfig = { providerBaseline.withUserToken(keys.load()) }
        let active: @Sendable () -> MetadataProviderConfig = {
            config().isEnabled(.tmdb) ? access() : MetadataProviderConfig(tmdb: .disabled)
        }
        self.baseline = baseline
        self.validator = validator
        self.diskCache = diskCache
        keyStore = keys
        providers = MetadataProviderSettingsModel(store: store)
        providerRuntime = runtime
        providerConfig = active
        artworkConfig = access
        shareComposition = ShareMetadataComposition(enrichmentConfig: config, providerConfig: active, providerRuntime: runtime)
        details = DetailMetadataResolver(providerConfig: active, settingsStore: store, runtime: runtime, baseline: baseline)
        // The router checks the live enabled set and order on every lookup.
        artwork = ArtworkRouter(config: access(), cache: diskCache, enrichmentBaseline: baseline, settingsStore: store)
        let budgets = CacheBudgetSettingsModel(store: CacheBudgetSettingsStore(defaults: defaults))
        cacheBudget = budgets
        artworkMemory = MacArtworkMemory(limit: budgets.settings.artworkCacheBytes)
        let limit = budgets.settings.metadataCacheBytes
        initialBudget = Task { await diskCache.setMaxBytes(limit) }
    }

    var enrichmentConfig: MetadataEnrichmentConfig { baseline.merged(withUserOverrides: providers.settings) }

    private func ratingConfig() -> RatingsServiceConfig {
        var config = RatingsServiceConfig.resolved()
        if !enrichmentConfig.isEnabled(.omdb) { config.omdbAPIKey = nil }
        switch providerConfig().tmdb {
        case .directToken(let token), .userToken(let token): config.tmdbBearerToken = token
        case .disabled, .proxy: config.tmdbBearerToken = nil
        }
        return config
    }

    func availableRatingSources() -> Set<RatingSource> {
        guard acceptsOnlineLookups, !OfflineMode.shared.isEnabled else { return [] }
        var sources = ratingConfig().availableRatingSources
        if !enrichmentConfig.isEnabled(.anilist) { sources.remove(.anilist) }
        return sources
    }

    func ratingProvider(for owner: MacLibrary) -> any ExternalRatingsProviding {
        if ratingViewer !== owner.viewer || ratingPolicy != providers.settings {
            ratingServices.removeAll()
            ratingViewer = owner.viewer
            ratingPolicy = providers.settings
        }
        if let cached = ratingServices[owner.contextID] { return cached }
        let config = ratingConfig()
        let service = RatingsServiceFactory.make(config: config, cacheDirectory: nil, includeAniList: enrichmentConfig.isEnabled(.anilist))
        ratingServices[owner.contextID] = service
        return service
    }

    var sections: MetadataProviderListLogic.Sections {
        MetadataProviderListLogic.sections(settings: providers.settings, baselineOrder: baseline.order,
                                           baselineDisabled: baseline.disabledSources)
    }

    var orderMode: MetadataProviderOrderMode {
        get { providers.settings.orderMode }
        set {
            providers.settings = MetadataProviderListLogic.settings(
                providers.settings, selecting: newValue, baselineOrder: baseline.order,
                baselineDisabled: baseline.disabledSources
            )
        }
    }

    func resetOrder() {
        providers.settings = MetadataProviderSettings(preferOnlineArtwork: providers.settings.preferOnlineArtwork)
    }

    func apply(_ action: OrderedVisibilityList.Action, to source: MetadataSource) {
        guard orderMode == .custom, let edit = OrderedVisibilityList.applying(action, to: source, in: sections) else { return }
        providers.settings.setLists(enabled: edit.sections.enabled, disabled: edit.sections.disabled)
    }

    func move(from offsets: IndexSet, to destination: Int, in displayed: MetadataProviderListLogic.Sections) {
        guard orderMode == .custom, sections == displayed else { return }
        let next = MetadataProviderListLogic.moving(fromOffsets: offsets, toOffset: destination, in: displayed)
        providers.settings.setLists(enabled: next.enabled, disabled: next.disabled)
    }

    /// Drafts and verification results expire with the editor, not the household.
    func makeKeyEditor() -> TMDBUserKeyModel {
        TMDBUserKeyModel(store: keyStore, validator: validator) { [providerRuntime] previous in
            if let id = TMDbAccess.userToken(previous).credentialID {
                await providerRuntime.invalidateCredential(id)
            }
        }
    }

    func commitKey(_ editor: TMDBUserKeyModel, remove: Bool = false) async {
        if remove {
            await editor.remove()
        } else {
            guard editor.canSaveDraft else { return }
            await editor.saveDraft()
        }
        guard editor.storageErrorMessage == nil else { return }
        await artwork.reconfigure(artworkConfig())
        ratingServices.removeAll()
        credentialRevision += 1
    }

    func applyCacheBudgets(_ settings: CacheBudgetSettings) async {
        let bounded = CacheBudgetSettings(artworkCacheBytes: settings.artworkCacheBytes,
                                          metadataCacheBytes: settings.metadataCacheBytes)
        cacheBudget.settings = bounded
        artworkMemory.setLimit(bounded.artworkCacheBytes)
        await initialBudget.value
        await diskCache.setMaxBytes(cacheBudget.settings.metadataCacheBytes)
    }

    func clearCaches() async {
        ratingServices.removeAll()
        artworkMemory.clear()
        await artwork.clearMemoryCache()
        await providerRuntime.resultCache.clear()
        await diskCache.clear()
    }

    func diagnosticsSnapshot() async -> MetadataEnrichmentDiagnosticsSnapshot {
        await initialBudget.value
        let captured = Date()
        let counts = await catalog?.metadataCountPerSource() ?? [:]
        let work = await catalog?.metadataWorkStatus() ?? .init()
        let breakers = await providerRuntime.breakerStates(tmdbCredentialID: providerConfig().tmdb.credentialID)
        return await MetadataEnrichmentDiagnosticsSnapshot(
            capturedAt: captured, metadataCountPerSource: counts, artworkCacheBytes: artworkMemory.byteCount,
            metadataCacheBytes: diskCache.currentByteSize(), resultCacheEntryCount: providerRuntime.resultCacheEntryCount(),
            providerBreakers: breakers, work: work
        )
    }
}

struct MacMetadataSettings: View {
    let session: MacSession

    static let searchEntries: [SettingsSearchEntry] = [
        .init("metadata-tmdb-key", page: .metadata, title: "TMDB key", keywords: "API token verify replace remove"),
        .init("metadata-diagnostics", page: .metadataDiagnostics, title: "Metadata diagnostics",
              keywords: "cache clear storage provider health results")
    ]
    static let searchIDs = ["metadata-order-mode", "metadata-provider-priority-enabled",
                            "artwork-cache-budget", "lookup-cache-budget"] + searchEntries.map(\.id)

    static func canEdit(_ session: MacSession) -> Bool {
        session.canManageProfiles && session.activeProfile?.isKids == false
            && session.viewer?.profileID == session.profileID && !session.needsUnlock
    }

    var body: some View {
        if Self.canEdit(session), let viewer = session.viewer {
            let access = MacMetadataAccess(session: session, viewer: viewer)
            Form {
                MacMetadataProviderEditor(access: access)
                MacMetadataKeySection(access: access)
                MacMetadataDiagnostics(access: access)
                MacSettingsSection(title: SettingsCopy.attributions, systemImage: "doc.text") {
                    ForEach(MetadataSourceAttribution.all.filter(\.isRequired)) { credit in
                        Text(verbatim: credit.notice).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .id(ObjectIdentifier(viewer))
        }
    }
}

@MainActor
private struct MacMetadataAccess {
    let session: MacSession
    let viewer: MacViewer
    var runtime: MacMetadataRuntime { session.metadata }
    var current: Bool { session.viewer === viewer && MacMetadataSettings.canEdit(session) }
}

private struct MacMetadataProviderEditor: View {
    let access: MacMetadataAccess
    @State private var resetting = false

    var body: some View {
        let runtime = access.runtime
        let custom = runtime.orderMode == .custom
        MacSettingsSection(title: "Providers", systemImage: "list.number") {
            Picker("Order", selection: Binding(get: { runtime.orderMode }, set: {
                if access.current { runtime.orderMode = $0 }
            })) {
                Text("Recommended").tag(MetadataProviderOrderMode.recommended)
                Text("Custom").tag(MetadataProviderOrderMode.custom)
            }
            .macSetting("metadata-order-mode")
            Text("Shared by all profiles.").font(.callout).foregroundStyle(.secondary)
            if !custom {
                Text("Plozz picks the best source for each field automatically.")
                    .font(.callout).foregroundStyle(.secondary)
                    .macSetting("metadata-provider-priority-enabled")
            }
        }
        if custom {
            let sections = runtime.sections
            MacSettingsSection(title: "Priority", systemImage: "arrow.up.arrow.down") {
                ForEach(MetadataProviderListLogic.listItems(for: sections), id: \.self) { item in
                    switch item {
                    case .element(let source):
                        MacMetadataSourceRow(access: access, source: source, enabled: sections.enabled)
                    case .divider:
                        Text("Disabled").font(.headline).moveDisabled(true)
                    case .disabledPlaceholder:
                        Text("Drag a provider here to turn it off").foregroundStyle(.secondary).moveDisabled(true)
                    }
                }
                .onMove { from, to in
                    if access.current { runtime.move(from: from, to: to, in: sections) }
                }
                Button("Reset to Recommended", role: .destructive) { resetting = true }
                    .confirmationDialog("Discard your custom order?", isPresented: $resetting, titleVisibility: .visible) {
                        Button("Reset to Recommended", role: .destructive) {
                            if access.current { runtime.resetOrder() }
                        }
                    }
            }
            .macSetting("metadata-provider-priority-enabled")
        }
    }
}

private struct MacMetadataSourceRow: View {
    let access: MacMetadataAccess
    let source: MetadataSource
    let enabled: [MetadataSource]

    var body: some View {
        let name = Text(verbatim: MetadataSourceAttribution.for(source)?.name ?? source.rawValue.capitalized)
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { enabled.contains(source) }, set: { apply($0 ? .show : .hide) })) {
                name.frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("metadata-enabled-\(source.rawValue)")
            if enabled.contains(source) {
                Button("Move Up", systemImage: "chevron.up") { apply(.moveUp) }
                    .labelStyle(.iconOnly).help("Move Up").accessibilityHint(name).disabled(enabled.first == source)
                Button("Move Down", systemImage: "chevron.down") { apply(.moveDown) }
                    .labelStyle(.iconOnly).help("Move Down").accessibilityHint(name).disabled(enabled.last == source)
            }
        }
    }

    private func apply(_ action: OrderedVisibilityList.Action) {
        if access.current { access.runtime.apply(action, to: source) }
    }
}

private struct MacMetadataKeySection: View {
    let access: MacMetadataAccess
    @State private var editor: TMDBUserKeyModel?
    @State private var confirming = false
    @State private var showVerification = false
    @State private var operation: Operation?
    private enum Operation { case verify, save, remove }

    var body: some View {
        MacSettingsSection(title: "Your Own TMDB Key", systemImage: "key") {
            if let editor {
                if editor.isConfigured {
                    Label("A TMDB key is saved on this Mac.", systemImage: "checkmark.seal")
                }
                SecureField("TMDB v4 API Read Access Token", text: Binding(
                    get: { editor.draftKey },
                    set: { editor.draftKey = $0; showVerification = false }
                ))
                .privacySensitive()
                .autocorrectionDisabled()
                if showVerification {
                    switch editor.verifyState {
                    case .idle: EmptyView()
                    case .verifying: Label("Checking…", systemImage: "hourglass")
                    case .valid: Label("Key verified", systemImage: "checkmark.circle")
                    case .invalid: Label("TMDB rejected this key. Check the token and try again.", systemImage: "xmark.octagon")
                    case .unreachable: Label("Couldn’t reach TMDB. Try again later.", systemImage: "wifi.exclamationmark")
                    }
                }
                if let error = editor.storageErrorMessage {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
                HStack {
                    Button("Verify Key") { operation = .verify }
                        .disabled(!editor.canSaveDraft && !editor.isConfigured)
                    Button(editor.isConfigured ? "Replace Key" : "Save Key") { operation = .save }
                        .disabled(!editor.canSaveDraft)
                    if editor.isConfigured {
                        Spacer()
                        Button("Remove Key", role: .destructive) { confirming = true }
                            .confirmationDialog("Remove the TMDB key for all profiles?", isPresented: $confirming,
                                                titleVisibility: .visible) {
                                Button("Remove Key", role: .destructive) { operation = .remove }
                            }
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .macSetting("metadata-tmdb-key")
        .disabled(operation != nil)
        .onAppear { editor = access.runtime.makeKeyEditor() }
        .onDisappear {
            editor?.draftKey = ""
            editor = nil
            operation = nil
            showVerification = false
            confirming = false
        }
        .task(id: operation) {
            guard let action = operation, let editor, access.current, !Task.isCancelled else { return }
            showVerification = action == .verify
            if action == .verify {
                await editor.verify()
            } else {
                await access.runtime.commitKey(editor, remove: action == .remove)
            }
            if self.editor === editor { operation = nil }
        }
    }
}

private struct MacMetadataDiagnostics: View {
    let access: MacMetadataAccess
    @State private var snapshot: MetadataEnrichmentDiagnosticsSnapshot?
    @State private var confirming = false
    @State private var request: Request? = .refresh
    private enum Request: Equatable { case refresh, clear, budgets(CacheBudgetSettings) }

    var body: some View {
        let runtime = access.runtime
        MacSettingsSection(title: "Diagnostics", systemImage: "chart.bar.xaxis") {
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { request = .refresh }
                    .disabled(request != nil)
                Spacer()
                if let snapshot {
                    Text("Updated \(snapshot.capturedAt, format: .dateTime.hour().minute().second())")
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .macSetting("metadata-diagnostics")
            if let snapshot {
                if let bytes = snapshot.artworkCacheBytes {
                    LabeledContent("Artwork in memory", value: Int64(bytes), format: .byteCount(style: .memory))
                }
                if let bytes = snapshot.metadataCacheBytes {
                    LabeledContent("Cached links", value: Int64(bytes), format: .byteCount(style: .file))
                }
                if let count = snapshot.resultCacheEntryCount {
                    LabeledContent("Cached results", value: count, format: .number)
                }
                let unavailable = snapshot.providerBreakers.filter(\.isTripped)
                LabeledContent("Temporarily unavailable providers", value: unavailable.count, format: .number)
                ForEach(unavailable) { breaker in
                    LabeledContent {
                        if let reason = breaker.trippedReason { Text(verbatim: reason.capitalized) }
                        else { Text("Unavailable") }
                    } label: {
                        Text(verbatim: MetadataSourceAttribution.for(breaker.source)?.name ?? breaker.source.rawValue)
                    }
                }
                if runtime.catalog != nil {
                    LabeledContent("Share scans") {
                        if snapshot.work.isRunning { Text("Running") }
                        else if snapshot.work.queuedBacklogs + snapshot.work.queuedItems > 0 {
                            Text("\(snapshot.work.queuedBacklogs + snapshot.work.queuedItems) queued")
                        } else { Text("Idle") }
                    }
                    if !snapshot.metadataCountPerSource.isEmpty {
                        DisclosureGroup("Stored Fields") {
                            ForEach(snapshot.metadataCountPerSource.keys.sorted { $0.rawValue < $1.rawValue }, id: \.self) { source in
                                LabeledContent {
                                    Text(snapshot.metadataCountPerSource[source, default: 0], format: .number)
                                } label: {
                                    Text(verbatim: MetadataSourceAttribution.for(source)?.name ?? source.rawValue.capitalized)
                                }
                            }
                        }
                    }
                }
            }
        }
        .task(id: request) {
            guard let action = request, access.current, !Task.isCancelled else { return }
            switch action {
            case .refresh: break
            case .clear: await runtime.clearCaches()
            case .budgets(let budgets): await runtime.applyCacheBudgets(budgets)
            }
            let updated = await runtime.diagnosticsSnapshot()
            guard !Task.isCancelled, access.current else { return }
            snapshot = updated
            request = nil
        }
        .onChange(of: runtime.credentialRevision) { if request == nil { request = .refresh } }
        MacSettingsSection(title: "Cache", systemImage: "internaldrive") {
            limitPicker("Artwork limit", key: \.artworkCacheBytes, options: [16, 32, 64, 128, 256])
                .macSetting("artwork-cache-budget")
            limitPicker("Lookups limit", key: \.metadataCacheBytes, options: [4, 8, 16, 32, 64])
                .macSetting("lookup-cache-budget")
            Button("Clear Cache", role: .destructive) { confirming = true }
                .confirmationDialog("Clear cached artwork and metadata?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Clear Cache", role: .destructive) { request = .clear }
                } message: {
                    Text("Plozz rebuilds these caches as you browse.")
                }
        }
        .disabled(request != nil)
    }

    private func limitPicker(_ title: LocalizedStringResource, key: WritableKeyPath<CacheBudgetSettings, Int>,
                             options: [Int]) -> some View {
        let budgets = access.runtime.cacheBudget
        let choices = Set(options.map { $0 << 20 } + [budgets.settings[keyPath: key]])
        return Picker(selection: Binding(get: { budgets.settings[keyPath: key] }, set: { bytes in
            var updated = budgets.settings
            updated[keyPath: key] = bytes
            request = .budgets(updated)
        })) {
            ForEach(choices.sorted(), id: \.self) { bytes in
                Text(Int64(bytes), format: .byteCount(style: .binary, allowedUnits: .mb)).tag(bytes)
            }
        } label: {
            Text(title)
        }
    }
}
#endif
