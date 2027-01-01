import CoreModels
import CoreNetworking
import Foundation

extension LiveTVImportModel {
    public func restoreCachedServerCatalogs(into model: LiveTVModel) async {
        _ = await restoreCachedServerCatalogs(into: model, replacingPreviewOnly: false, replacing: nil)
    }

    func restoreCachedServerCatalogs(into model: LiveTVModel, replacingPreviewOnly: Bool) async {
        _ = await restoreCachedServerCatalogs(into: model, replacingPreviewOnly: replacingPreviewOnly, replacing: nil)
    }

    package func restoreCachedServerCatalogs(
        into model: LiveTVModel,
        replacingPreviewOnly: Bool = false,
        replacing replacement: (source: LiveTVServerSource, authorizationID: String, snapshot: ServerLiveTVCatalogSnapshot)?
    ) async -> Bool {
        let request = serverRevision
        for source in configuration.servers where source.isEnabled {
            if let replacement, replacement.source != source { continue }
            guard request == serverRevision, !Task.isCancelled,
                  ensureCatalogAuthorization(into: model) else { return false }
            guard let context = authorizedContext(for: source) else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            if replacingPreviewOnly {
                guard context.kind == .iptv, cachedServerCatalogs[source.id]?.isProvisional == true else { continue }
            }
            if serverSources.first(where: { $0.id == source.id })?.phase == .loading { continue }
            if let replacement {
                guard replacement.authorizationID == context.authorizationID else { return false }
                serverSourceRevisions[source.id, default: 0] &+= 1
            }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            if replacement == nil, let cached = cachedServerCatalogs[source.id], !cached.isProvisional,
               cached.authorizationID == context.authorizationID, cached.kind == context.kind,
               serverSources.first(where: { $0.id == source.id })?.phase == .loaded { continue }
            do {
                let revision = replacement == nil ? try? await context.provider.liveTVLineupRevision() : nil
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let snapshot: ServerLiveTVCatalogSnapshot
                if let replacement {
                    snapshot = replacement.snapshot
                } else {
                    guard let saved = try await context.provider.cachedLiveTVCatalog() else { continue }
                    snapshot = saved
                }
                try Task.checkCancellation()
                if snapshot.supportsGuide {
                    warmSavedGuideRead(snapshot.channels.prefix(16).map(\.id), provider: context.provider, now: model.now)
                }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let lineup = serverLineupInput(model)
                let mapping = Task.detached {
                    let read = Self.normalized(snapshot.channels, context: context)
                    let filtered = Self.filteringChannels(lineup, from: read, source: source, context: context)
                    var built = try await LiveTVServerCatalog.build(
                        source: source, context: context, channels: filtered.kept
                    )
                    built.mayContainAdult = lineup?.lineup.includesAdult == true
                    return (built, filtered.result)
                }
                let (mapped, lineupRows) = try await withTaskCancellationHandler {
                    try await mapping.value
                } onCancel: { mapping.cancel() }
                try Task.checkCancellation()
                let previous = cachedServerCatalogs[source.id]
                var restored = mapped
                restored.lineupStamp = .init(source: source, revision: revision, input: lineup)
                let includeFilterIndexes = replacement != nil || model.selectedFavoriteFilterID != nil
                await preparePublication(
                    replacing: source.id, with: restored, into: model,
                    includeFilterIndexes: includeFilterIndexes
                )
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                if snapshot.supportsGuide, let previous, previous.isProvisional,
                   previous.kind == restored.kind, previous.authorizationID == restored.authorizationID,
                   previous.viewerScopeID == restored.viewerScopeID {
                    let inline = Set(restored.programsByChannel.keys)
                    let references = restored.references
                    let carried = previous.programs.filter {
                        references[$0.channelID] != nil && !inline.contains($0.channelID) && $0.end > model.now
                    }
                    if !carried.isEmpty {
                        restored.mergePrograms(carried, replacing: [], from: model.now, to: .distantFuture)
                    }
                }
                cachedServerCatalogs[source.id] = restored
                do {
                    try validateCacheBudget()
                    try publishPlaylists(into: model)
                } catch {
                    cachedServerCatalogs[source.id] = previous
                    throw error
                }
                recordServerLineup(lineupRows, source: source, kind: context.kind)
                if replacement != nil { removeServerGuideWindows(source.id) }
                updateServerStatus(source.id) {
                    $0.phase = .loaded
                    if replacement != nil { $0.guidePhase = .idle }
                    $0.failure = nil
                    $0.channelCount = lineupRows?.kept.count ?? restored.channels.count
                    $0.programCount = restored.programCount
                    $0.availability = .init(
                        status: snapshot.channels.isEmpty ? .noChannels : .available,
                        channelCount: snapshot.channels.count, supportsGuide: snapshot.supportsGuide
                    )
                    $0.guideFailure = restored.inlineGuideFailure
                }
                model.prepareFilterIndexesInBackground()
                if snapshot.supportsGuide {
                    Task { @MainActor [weak self] in
                        await self?.refreshServerDiscontinuedChannels(
                            for: source, context: context, request: request, sourceRevision: sourceRevision, into: model
                        )
                    }
                }
                if replacement != nil { return true }
            } catch {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                      !isCancellation(error) else { continue }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                PlozzLog.app.error("Saved server Live TV catalogue could not be restored")
                updateServerStatus(source.id) {
                    $0.phase = .failed
                    $0.failure = .sanitized(error, fallback: .invalidCatalog)
                }
            }
        }
        captureServerGuideSnapshot(now: model.now)
        return replacement == nil
    }

    private func warmSavedGuideRead(_ nativeIDs: [String], provider: any ServerLiveTVProviding, now: Date) {
        guard !nativeIDs.isEmpty else { return }
        Task.detached(priority: .utility) {
            _ = try? await provider.cachedLiveTVGuide(channelIDs: nativeIDs, from: now, to: now.addingTimeInterval(3_600))
        }
    }

    func serverLineupInput(_ model: LiveTVModel) -> (lineup: LiveTVLineup, keepIDs: Set<String>)? {
        lineupToLoad().map { ($0, model.favoriteIDs.union(model.recentChannelIDs)) }
    }

    nonisolated static func normalized(
        _ channels: [ServerLiveTVChannel], context: LiveTVAuthorizedServerProvider
    ) -> [ServerLiveTVChannel] {
        context.kind == .iptv ? LiveTVCountryConvention.normalizing(channels) : channels
    }

    nonisolated static func filteringChannels(
        _ input: (lineup: LiveTVLineup, keepIDs: Set<String>)?, from channels: [ServerLiveTVChannel],
        source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider
    ) -> (kept: [ServerLiveTVChannel], result: LiveTVLineupFilter.Result<ServerLiveTVChannel>?) {
        if let result = applyingLineup(input, to: channels, source: source, context: context) {
            return (result.kept, result)
        }
        return (LiveTVLineupFilter.withoutAdult(channels), nil)
    }

    nonisolated static func applyingLineup(
        _ input: (lineup: LiveTVLineup, keepIDs: Set<String>)?, to channels: [ServerLiveTVChannel],
        source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider
    ) -> LiveTVLineupFilter.Result<ServerLiveTVChannel>? {
        guard let input else { return nil }
        return LiveTVLineupFilter.apply(
            input.lineup, to: channels, keepIDs: input.keepIDs,
            scopedID: { LiveTVServerCatalog.channelID(source: source, nativeID: $0.id) },
            serverKeepPrefix: source.id + "\u{1F}" + source.accountID + "\u{1F}",
            audit: LiveTVLineupAudit(source: "server"))
    }

    func recordServerLineup(
        _ result: LiveTVLineupFilter.Result<ServerLiveTVChannel>?, source: LiveTVServerSource, kind: LiveTVSource
    ) {
        guard let result else { return }
        result.audit?.finishInBackground()
        recordLineup(
            sourceID: "server:" + source.id, inventory: result.inventory, leftOut: result.leftOut,
            summary: result.summary, kind: kind.rawValue)
    }

    public func setServerEnabled(
        _ sourceID: String, enabled: Bool, into model: LiveTVModel
    ) throws {
        guard let index = configuration.servers.firstIndex(where: { $0.id == sourceID }) else {
            throw LiveTVSourcesValidationError.invalidSourceID
        }
        var updated = configuration
        updated.servers[index].isEnabled = enabled
        try applyConfiguration(updated, into: model)
    }

    public func setServerProviderResolver(
        _ resolver: @escaping LiveTVServerProviderResolver, into model: LiveTVModel
    ) throws {
        serverRevision &+= 1
        cancelServerGuideRequests()
        serverProviderResolver = resolver
        _ = retireUnauthorizedCatalogs(resetLoading: true)
        try publishPlaylists(into: model)
    }

    func retireUnauthorizedCatalogs(resetLoading: Bool = false) -> Bool {
        var retired = false
        for index in serverSources.indices {
            if !resetLoading && cachedServerCatalogs[serverSources[index].id] == nil { continue }
            if resetLoading {
                if serverSources[index].phase == .loading { serverSources[index].phase = .idle }
                if serverSources[index].guidePhase == .loading { serverSources[index].guidePhase = .idle }
            }
            let source = serverSources[index].source
            guard source.isEnabled else { continue }
            let context = authorizedContext(for: source)
            if context == nil || cachedServerCatalogs[source.id].map({
                $0.authorizationID != context?.authorizationID || $0.kind != context?.kind
                    || $0.viewerScopeID != context?.viewerScopeID
            }) == true {
                retired = true
                cachedServerCatalogs[source.id] = nil
                removeServerGuideWindows(source.id)
                serverSources[index] = LiveTVServerSourceStatus(source: source)
                if context == nil {
                    serverSources[index].phase = .failed
                    serverSources[index].failure = .accountUnavailable
                }
            }
        }
        if retired { LiveTVModel.clearCachedDeduplication() }
        return retired
    }

    @discardableResult
    public func reloadServers(into model: LiveTVModel, forceRefresh: Bool = true) async -> ReloadResult {
        await reloadServersResult(into: model, forceRefresh: forceRefresh)
    }

    func reloadServersResult(
        into model: LiveTVModel, forceRefresh: Bool, sourceID: String? = nil, warmGuides: Bool = true
    ) async -> ReloadResult {
        openTrace("server.reloadEntry")
        if let sourceID { serverSourceRevisions[sourceID, default: 0] &+= 1 }
        else { serverRevision &+= 1 }
        cancelServerGuideRequests(sourceID: sourceID)
        let request = serverRevision
        do { try configuration.validate() }
        catch {
            for index in serverSources.indices {
                serverSources[index].phase = .failed
                serverSources[index].failure = .invalidCatalog
                serverSources[index].guidePhase = .idle
            }
            return .completed
        }
        for index in serverSources.indices where sourceID == nil || serverSources[index].id == sourceID {
            if serverSources[index].phase == .loading { serverSources[index].phase = .idle }
            if serverSources[index].guidePhase == .loading { serverSources[index].guidePhase = .idle }
        }
        let sources = serverSources.map(\.source).filter {
            $0.isEnabled && (sourceID == nil || $0.id == sourceID)
        }
        var result = ReloadResult.completed
        var pendingGuides: [
            (source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
             revision: Int, availability: ServerLiveTVAvailability, savedRows: Task<Void, Never>?)
        ] = []
        defer { for pending in pendingGuides { pending.savedRows?.cancel() } }
        for source in sources {
            guard request == serverRevision, !Task.isCancelled else { return .cancelled }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            guard configuration.servers.contains(where: {
                $0.id == source.id && $0.accountID == source.accountID && $0.isEnabled
            }) else { continue }
            guard let context = authorizedContext(for: source) else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            if let cached = cachedServerCatalogs[source.id],
               cached.authorizationID != context.authorizationID || cached.kind != context.kind {
                cachedServerCatalogs[source.id] = nil
                removeServerGuideWindows(source.id)
                try? publishPlaylists(into: model)
            }
            updateServerStatus(source.id) {
                $0.phase = .loading
                $0.failure = nil
                $0.guideFailure = nil
                $0.guidePhase = .idle
            }
            var provisionalGuide: Task<Void, Never>?
            defer { provisionalGuide?.cancel() }
            do {
                let started = Date()
                let discovery = try await context.provider.discoverLiveTV(forceRefresh: forceRefresh)
                let availability = discovery.availability
                let availabilityElapsed = HandoffDiagnostics.ms(started)
                openTrace("server.availabilityDone")
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                updateServerStatus(source.id) { $0.availability = availability }
                switch availability.status {
                case .notConfigured, .noChannels, .permissionDenied, .subscriptionRequired,
                     .serviceUnavailable, .unsupportedAPI:
                    if availability.status != .serviceUnavailable {
                        cachedServerCatalogs[source.id] = nil
                        removeServerGuideWindows(source.id)
                    }
                    updateServerStatus(source.id) {
                        $0.channelCount = cachedServerCatalogs[source.id]?.channels.count ?? 0
                        $0.programCount = cachedServerCatalogs[source.id]?.programs.count ?? 0
                        $0.lastRefresh = Date()
                        switch availability.status {
                        case .permissionDenied: $0.failure = .permissionDenied
                        case .subscriptionRequired: $0.failure = .subscriptionRequired
                        case .serviceUnavailable: $0.failure = .serviceUnavailable
                        case .unsupportedAPI: $0.failure = .unsupportedAPI
                        default: $0.failure = nil
                        }
                        $0.phase = $0.failure == nil ? .loaded : .failed
                    }
                    try publishPlaylists(into: model)
                    continue
                case .available, .unsupportedPlaybackMode:
                    break
                }
                if context.kind != .iptv, availability.supportsGuide,
                   let provisional = cachedServerCatalogs[source.id], provisional.isProvisional,
                   provisional.authorizationID == context.authorizationID {
                    openTrace("guide.boundedBegin")
                    let provisionalIDs = provisional.channels.map(\.id)
                    provisionalGuide = Task { [self] in
                        _ = await reloadServerGuidesResult(
                            channelIDs: provisionalIDs, from: model.now, to: model.now.addingTimeInterval(21_600),
                            into: model, force: false
                        )
                        openTrace("guide.boundedDone")
                        HandoffDiagnostics.emit(
                            "LIVE_TV event=lastSeenGuide rows=\(provisionalIDs.count) elapsed=\(HandoffDiagnostics.ms(started))")
                    }
                }
                let lineup = serverLineupInput(model)
                let revision = discovery.channels == nil ? try? await context.provider.liveTVLineupRevision() : nil
                try Task.checkCancellation()
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let stamp = LiveTVServerLineupStamp(source: source, revision: revision, input: lineup)
                let channelCount: Int
                let hasNoChannels: Bool
                if !forceRefresh, let stamp, let published = cachedServerCatalogs[source.id], !published.isProvisional,
                   published.lineupStamp == stamp, published.authorizationID == context.authorizationID,
                   published.kind == context.kind, published.viewerScopeID == context.viewerScopeID {
                    channelCount = published.channels.count
                    hasNoChannels = published.channels.isEmpty && availability.channelCount == 0
                    openTrace("lineup.unchanged")
                    model.prepareFilterIndexesInBackground()
                    HandoffDiagnostics.emit(
                        "LIVE_TV event=serverLineupUnchanged kind=\(context.kind.rawValue) channels=\(channelCount)"
                            + " elapsed=\(HandoffDiagnostics.ms(started))")
                } else {
                    let readChannels = try await discovery.lineup(from: context.provider)
                    let lineupElapsed = HandoffDiagnostics.ms(started)
                    openTrace("lineup.readDone")
                    try Task.checkCancellation()
                    guard acceptServerResult(
                        source, context: context, request: request, sourceRevision: sourceRevision, into: model
                    ) else { continue }
                    let mapping = Task.detached(priority: .userInitiated) {
                        let read = Self.normalized(readChannels, context: context)
                        let filtered = Self.filteringChannels(lineup, from: read, source: source, context: context)
                        var built = try await LiveTVServerCatalog.build(
                            source: source, context: context, channels: filtered.kept
                        )
                        built.mayContainAdult = lineup?.lineup.includesAdult == true
                        return (built, filtered.result, filtered.kept.count)
                    }
                    var (catalog, lineupRows, keptCount) = try await withTaskCancellationHandler {
                        try await mapping.value
                    } onCancel: { mapping.cancel() }
                    let mappingElapsed = HandoffDiagnostics.ms(started)
                    openTrace("lineup.mapped")
                    try Task.checkCancellation()
                    guard acceptServerResult(
                        source, context: context, request: request, sourceRevision: sourceRevision, into: model
                    ) else { continue }
                    await preparePublication(replacing: source.id, with: catalog, into: model)
                    let preparedElapsed = HandoffDiagnostics.ms(started)
                    openTrace("lineup.prepared")
                    try Task.checkCancellation()
                    guard acceptServerResult(
                        source, context: context, request: request, sourceRevision: sourceRevision, into: model
                    ) else { continue }
                    let previous = cachedServerCatalogs[source.id]
                    if let previous {
                        let known = Set(catalog.channels.map(\.id))
                        var programs = Dictionary(uniqueKeysWithValues: previous.programs.filter {
                            known.contains($0.channelID)
                        }.map { ($0.id, $0) })
                        for program in catalog.programs { programs[program.id] = program }
                        catalog.programs = programs.values.sorted { $0.id < $1.id }
                        if !forceRefresh {
                            catalog.pendingGuideChannelIDs.subtract(previous.references.keys.filter {
                                !previous.pendingGuideChannelIDs.contains($0)
                            })
                            catalog.discontinuedChannelIDs = previous.discontinuedChannelIDs.intersection(known)
                            catalog.openChannelIDs = previous.openChannelIDs.intersection(known)
                        }
                    }
                    catalog.lineupStamp = stamp
                    cachedServerCatalogs[source.id] = catalog
                    do {
                        try validateCacheBudget()
                        try publishPlaylists(into: model)
                    } catch {
                        cachedServerCatalogs[source.id] = previous
                        throw LiveTVServerImportError.invalidCatalog
                    }
                    if forceRefresh && context.provider.usesPerChannelLiveTVGuide {
                        removeServerGuideWindows(source.id)
                    }
                    openTrace("lineup.published")
                    recordServerLineup(lineupRows, source: source, kind: context.kind)
                    HandoffDiagnostics.emit(
                        "LIVE_TV event=serverLineupReady kind=\(context.kind.rawValue) channels=\(keptCount) read=\(readChannels.count)"
                            + " availability=\(availabilityElapsed) lineup=\(lineupElapsed)"
                            + " mapped=\(mappingElapsed) prepared=\(preparedElapsed) published=\(HandoffDiagnostics.ms(started))")
                    channelCount = keptCount
                    hasNoChannels = readChannels.isEmpty
                }
                saveLastSeen(from: model)
                guard let catalog = cachedServerCatalogs[source.id] else { continue }
                retainServerGuideChannels(Set(catalog.channels.map(\.id)), sourceID: source.id)
                updateServerStatus(source.id) {
                    $0.phase = .loaded
                    if hasNoChannels {
                        $0.availability = ServerLiveTVAvailability(
                            status: .noChannels, supportsGuide: availability.supportsGuide
                        )
                    }
                    $0.channelCount = channelCount
                    $0.programCount = catalog.programCount
                    $0.lastRefresh = Date()
                    $0.guideFailure = catalog.inlineGuideFailure
                }
                if channelCount > 0 {
                    pendingGuides.append((source, context, sourceRevision, availability, provisionalGuide))
                    provisionalGuide = nil
                }
            } catch {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision) else {
                    continue
                }
                if isCancellation(error) {
                    updateServerStatus(source.id) { $0.phase = .idle; $0.guidePhase = .idle }
                    return .cancelled
                }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: sourceRevision, into: model
                ) else { continue }
                let failure = LiveTVServerImportError.sanitized(error, fallback: .serviceUnavailable)
                if failure == .permissionDenied || failure == .subscriptionRequired || failure == .accountUnavailable {
                    cachedServerCatalogs[source.id] = nil
                    removeServerGuideWindows(source.id)
                    try? publishPlaylists(into: model)
                }
                updateServerStatus(source.id) {
                    $0.phase = .failed
                    $0.failure = failure
                    $0.channelCount = cachedServerCatalogs[source.id]?.channels.count ?? 0
                }
            }
        }
        for pending in pendingGuides {
            guard request == serverRevision, !Task.isCancelled else { return .cancelled }
            let source = pending.source
            let context = pending.context
            guard acceptServerResult(
                source, context: context, request: request, sourceRevision: pending.revision, into: model
            ) else { continue }
            do {
                if !pending.availability.supportsGuide {
                    guard let supportsGuide = try await context.provider.completeLiveTVGuideDiscovery() else { continue }
                    try Task.checkCancellation()
                    guard acceptServerResult(
                        source, context: context, request: request, sourceRevision: pending.revision, into: model
                    ), let catalog = cachedServerCatalogs[source.id] else { continue }
                    updateServerStatus(source.id) {
                        $0.availability = .init(
                            status: pending.availability.status,
                            channelCount: catalog.channels.count, supportsGuide: supportsGuide
                        )
                    }
                    guard supportsGuide else { continue }
                }
                await pending.savedRows?.value
                guard warmGuides else {
                    await refreshServerDiscontinuedChannels(
                        for: source, context: context, request: request, sourceRevision: pending.revision, into: model
                    )
                    continue
                }
                guard request == serverRevision, !Task.isCancelled else { return .cancelled }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: pending.revision, into: model
                ), let catalog = cachedServerCatalogs[source.id] else { continue }
                let warmup = context.kind == .plex || context.provider.usesPerChannelLiveTVGuide
                    ? Array(catalog.channels.prefix(Self.serverGuideWarmupChannelLimit)) : catalog.channels
                let start = context.provider.usesPerChannelLiveTVGuide ? Self.guideStart(at: model.now) : model.now
                result = result.merging(await reloadServerGuidesResult(
                    channelIDs: warmup.map(\.id), from: start, to: start.addingTimeInterval(21_600),
                    into: model, force: !context.provider.usesPerChannelLiveTVGuide
                ))
            } catch {
                if isCancellation(error) { return .cancelled }
                guard acceptServerResult(
                    source, context: context, request: request, sourceRevision: pending.revision, into: model
                ) else { continue }
                updateServerStatus(source.id) {
                    $0.guidePhase = .failed
                    $0.guideFailure = .sanitizedGuide(error)
                }
                result = .failed
            }
        }
        captureServerGuideSnapshot(now: model.now)
        return result
    }

    func applyServerConfiguration(_ sources: [LiveTVServerSource]) {
        let previous = serverSources.reduce(into: [String: LiveTVServerSourceStatus]()) { $0[$1.id] = $1 }
        let current = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        for id in Set(previous.keys).union(current.keys) {
            if previous[id]?.source.accountID != current[id]?.accountID
                || previous[id]?.source.isEnabled != current[id]?.isEnabled {
                serverSourceRevisions[id, default: 0] &+= 1
                removeServerGuideWindows(id)
            }
        }
        let retained = Set(sources.filter {
            $0.isEnabled && previous[$0.id]?.source.accountID == $0.accountID
        }.map(\.id))
        cachedServerCatalogs = cachedServerCatalogs.filter { retained.contains($0.key) }
        serverSources = sources.map { source in
            var status = LiveTVServerSourceStatus(source: source)
            if retained.contains(source.id), let old = previous[source.id] {
                status.phase = old.phase
                status.guidePhase = old.guidePhase
                status.availability = old.availability
                status.failure = old.failure
                status.guideFailure = old.guideFailure
                status.channelCount = old.channelCount
                status.programCount = old.programCount
                status.lastRefresh = old.lastRefresh
                status.lastGuideRefresh = old.lastGuideRefresh
            }
            return status
        }
    }

    func authorizedContext(for source: LiveTVServerSource) -> LiveTVAuthorizedServerProvider? {
        guard let context = serverProviderResolver(source.accountID), context.accountID == source.accountID,
              !context.authorizationID.isEmpty, [.jellyfin, .plex, .emby, .iptv].contains(context.kind)
        else { return nil }
        return context
    }

    func currentServerRequest(_ source: LiveTVServerSource, request: Int, sourceRevision: Int) -> Bool {
        request == serverRevision && serverSourceRevisions[source.id, default: 0] == sourceRevision
            && configuration.servers.contains { $0.id == source.id && $0.accountID == source.accountID && $0.isEnabled }
    }

    func acceptServerResult(
        _ source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
        request: Int, sourceRevision: Int, into model: LiveTVModel
    ) -> Bool {
        guard currentServerRequest(source, request: request, sourceRevision: sourceRevision) else { return false }
        guard let current = authorizedContext(for: source),
              current.authorizationID == context.authorizationID, current.kind == context.kind,
              current.viewerScopeID == context.viewerScopeID else {
            discardUnauthorizedSource(source.id, into: model)
            return false
        }
        return true
    }

    func discardUnauthorizedSource(_ id: String, into model: LiveTVModel) {
        cachedServerCatalogs[id] = nil
        removeServerGuideWindows(id)
        updateServerStatus(id) {
            $0.phase = .failed
            $0.guidePhase = .idle
            $0.availability = nil
            $0.failure = .accountUnavailable
            $0.guideFailure = nil
            $0.channelCount = 0
            $0.programCount = 0
        }
        try? publishPlaylists(into: model)
    }

    func updateServerStatus(_ id: String, _ update: (inout LiveTVServerSourceStatus) -> Void) {
        guard let index = serverSources.firstIndex(where: { $0.id == id }) else { return }
        update(&serverSources[index])
    }
}
