import CoreModels
import CoreNetworking
import Foundation

extension LiveTVImportModel {
    public static let serverGuideWarmupChannelLimit = 12
    public static let maximumServerGuideRequestDuration: TimeInterval = 48 * 3_600
    public static let maximumServerGuideChannelsPerRequest = 2_000
    private static let maximumServerGuideWindows = 128
    static let maximumHeldServerListings = 30_000
    static let retainedServerListings = 20_000

    public static func guideStart(at date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 1_800) * 1_800)
    }

    public func preloadCachedServerGuides(
        channelIDs: [String], from: Date, to: Date, into model: LiveTVModel
    ) async {
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted && serverChannelReferences[$0] != nil }
        guard !requestedIDs.isEmpty else { return }
        noteServerGuideUse(requestedIDs)
        let duration = to.timeIntervalSince(from)
        guard from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite, duration > 0,
              duration <= Self.maximumServerGuideRequestDuration * Double(Self.maximumServerGuideWindows) else {
            return
        }
        let request = serverRevision
        for source in configuration.servers where source.isEnabled {
            guard request == serverRevision, !Task.isCancelled else { return }
            let globalIDs = requestedIDs.filter {
                serverChannelReferences[$0]?.sourceID == source.id
                    && serverChannelReferences[$0]?.accountID == source.accountID
            }
            guard !globalIDs.isEmpty, let cachedCatalog = cachedServerCatalogs[source.id],
                  (serverSources.first(where: { $0.id == source.id })?.availability?.supportsGuide
                    ?? cachedCatalog.isProvisional) == true
            else { continue }
            guard let context = authorizedContext(for: source),
                  cachedServerCatalogs[source.id]?.authorizationID == context.authorizationID,
                  cachedServerCatalogs[source.id]?.kind == context.kind else { continue }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            var start = from
            while start < to {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                      !Task.isCancelled else { return }
                let end = min(to, start.addingTimeInterval(Self.maximumServerGuideRequestDuration))
                guard end > start else { return }
                let chunkStart = start
                start = end
                let missingIDs = globalIDs.filter {
                    switch serverGuideState(channelID: $0, from: chunkStart, to: end) {
                    case .noListings: return false
                    case .loading:
                        return !serverGuideCoveragePhases(channelID: $0, from: chunkStart, to: end)
                            .allSatisfy { $0 == .loaded }
                    default: return true
                    }
                }
                for offset in stride(from: 0, to: missingIDs.count, by: Self.maximumServerGuideChannelsPerRequest) {
                    guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                          !Task.isCancelled else { return }
                    let batch = Array(missingIDs[offset..<min(
                        missingIDs.count, offset + Self.maximumServerGuideChannelsPerRequest
                    )])
                    let nativeIDs = batch.compactMap { serverChannelReferences[$0]?.channelID }
                    guard nativeIDs.count == batch.count else { continue }
                    guard let nativePrograms = try? await context.provider.cachedLiveTVGuide(
                        channelIDs: nativeIDs, from: chunkStart, to: end
                    ), !nativePrograms.isEmpty else { continue }
                    await guideMotion.waitUntilStopped()
                    guard !Task.isCancelled,
                          acceptServerResult(
                            source, context: context, request: request, sourceRevision: sourceRevision, into: model
                          ),
                          var catalog = cachedServerCatalogs[source.id] else { return }
                    let requested = Set(batch)
                    guard let programs = try? catalog.mapPrograms(nativePrograms, source: source).filter({
                        requested.contains($0.channelID) && $0.end > chunkStart && $0.start < end
                    }), !programs.isEmpty else { continue }
                    let covered = Set(programs.map(\.channelID))
                    let previous = cachedServerCatalogs[source.id]
                    let programsChanged = catalog.mergePrograms(
                        programs, replacing: covered, from: chunkStart, to: end
                    )
                    let pendingChanged = !catalog.pendingGuideChannelIDs.isDisjoint(with: covered)
                    guard programsChanged || pendingChanged else { continue }
                    catalog.pendingGuideChannelIDs.subtract(covered)
                    let dropped = dropDistantListings(from: &catalog, sourceID: source.id, keeping: Set(globalIDs), playing: model)
                    cachedServerCatalogs[source.id] = catalog
                    do {
                        try validateCacheBudget()
                        try publishServerGuideBatch(
                            incoming: programs, replacing: covered, from: chunkStart, to: end,
                            dropping: dropped, into: model
                        )
                        commitDroppedListings(dropped, sourceID: source.id)
                        if reportedSavedListings != request {
                            reportedSavedListings = request
                            HandoffDiagnostics.emit("LIVE_TV event=savedListings rows=\(covered.count)")
                        }
                    } catch {
                        cachedServerCatalogs[source.id] = previous
                    }
                }
            }
            Task { @MainActor [weak self] in
                await self?.refreshServerDiscontinuedChannels(
                    for: source, context: context, request: request, sourceRevision: sourceRevision, into: model,
                    afterFetch: false
                )
            }
        }
    }

    public func reloadServerGuides(
        channelIDs: [String], from: Date, to: Date, into model: LiveTVModel, force: Bool = false
    ) async {
        _ = await reloadServerGuidesResult(channelIDs: channelIDs, from: from, to: to, into: model, force: force)
    }

    func reloadServerGuidesResult(
        channelIDs: [String], from: Date, to: Date, into model: LiveTVModel, force: Bool
    ) async -> ReloadResult {
        await ServerLiveTVGuideRefreshScope.$current.withValue(ServerLiveTVGuideRefreshScope()) {
            await reloadServerGuideBatches(channelIDs: channelIDs, from: from, to: to, into: model, force: force)
        }
    }

    private func reloadServerGuideBatches(
        channelIDs: [String], from: Date, to: Date, into model: LiveTVModel, force: Bool
    ) async -> ReloadResult {
        var seen = Set<String>()
        let requestedIDs = channelIDs.filter { seen.insert($0).inserted && serverChannelReferences[$0] != nil }
        guard !requestedIDs.isEmpty else { return .completed }
        noteServerGuideUse(requestedIDs)
        let duration = to.timeIntervalSince(from)
        guard from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite, duration > 0,
              duration <= Self.maximumServerGuideRequestDuration * Double(Self.maximumServerGuideWindows) else {
            for id in Set(requestedIDs.compactMap { serverChannelReferences[$0]?.sourceID }) {
                updateServerStatus(id) { $0.guidePhase = .failed; $0.guideFailure = .invalidGuide }
            }
            return .failed
        }
        let request = serverRevision
        var result = ReloadResult.completed
        for source in configuration.servers where source.isEnabled {
            guard request == serverRevision, !Task.isCancelled else { return .cancelled }
            let globalIDs = requestedIDs.filter {
                serverChannelReferences[$0]?.sourceID == source.id
                    && serverChannelReferences[$0]?.accountID == source.accountID
            }
            guard !globalIDs.isEmpty, cachedServerCatalogs[source.id] != nil,
                  serverSources.first(where: { $0.id == source.id })?.availability?.supportsGuide == true
            else { continue }
            guard let context = authorizedContext(for: source) else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            guard cachedServerCatalogs[source.id]?.authorizationID == context.authorizationID,
                  cachedServerCatalogs[source.id]?.kind == context.kind else {
                discardUnauthorizedSource(source.id, into: model)
                continue
            }
            let sourceRevision = serverSourceRevisions[source.id, default: 0]
            var start = from
            while start < to {
                guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                      !Task.isCancelled else { return .cancelled }
                let end = min(to, start.addingTimeInterval(Self.maximumServerGuideRequestDuration))
                guard end > start else {
                    updateServerStatus(source.id) { $0.guidePhase = .failed; $0.guideFailure = .invalidGuide }
                    return .failed
                }
                let chunkStart = start
                start = end
                let missingIDs = globalIDs.filter {
                    if force { return true }
                    if context.kind == .iptv,
                       serverGuideCoveragePhases(
                        channelID: $0, from: chunkStart, to: end, validatedAt: guideClock()
                       ).contains(nil) { return true }
                    switch serverGuideState(channelID: $0, from: chunkStart, to: end) {
                    case .noListings: return false
                    case .loading:
                        return !serverGuideCoveragePhases(channelID: $0, from: chunkStart, to: end)
                            .allSatisfy { $0 == .loaded || $0 == .loading }
                    default: return true
                    }
                }
                for offset in stride(from: 0, to: missingIDs.count, by: Self.maximumServerGuideChannelsPerRequest) {
                    guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
                          !Task.isCancelled else { return .cancelled }
                    let batch = Array(missingIDs[offset..<min(
                        missingIDs.count, offset + Self.maximumServerGuideChannelsPerRequest
                    )])
                    let nativeIDs = batch.compactMap { serverChannelReferences[$0]?.channelID }
                    guard nativeIDs.count == batch.count else { continue }
                    let window = beginServerGuideWindow(
                        sourceID: source.id, channelIDs: batch, from: chunkStart, to: end
                    )
                    do {
                        openTrace("guide.providerReadBegin")
                        let nativePrograms: [ServerLiveTVProgramme]
                        var partialFailure: LiveTVServerImportError?
                        do {
                            nativePrograms = try await context.provider.liveTVGuide(
                                channelIDs: nativeIDs, from: chunkStart, to: end
                            ) { @MainActor rows in
                                await self.guideMotion.waitUntilStopped()
                                try self.publishGuidePreview(
                                    rows, window: window, source: source, context: context,
                                    request: request, sourceRevision: sourceRevision, into: model
                                )
                            }
                        } catch let partial as ServerLiveTVPartialGuideError {
                            let failure = LiveTVServerImportError.sanitizedGuide(partial.failure)
                            guard !isCancellation(partial.failure), failure != .permissionDenied,
                                  failure != .subscriptionRequired else { throw partial.failure }
                            nativePrograms = partial.programmes
                            partialFailure = failure
                        }
                        openTrace("guide.providerReadDone")
                        await guideMotion.waitUntilStill()
                        try Task.checkCancellation()
                        guard activeServerGuideRequests.contains(window.id) else { return .cancelled }
                        guard acceptServerResult(
                            source, context: context, request: request, sourceRevision: sourceRevision, into: model
                        ) else { return .cancelled }
                        guard var catalog = cachedServerCatalogs[source.id] else { return .cancelled }
                        let requested = Set(batch)
                        let programs = try catalog.mapPrograms(nativePrograms, source: source).filter {
                            requested.contains($0.channelID) && $0.end > chunkStart && $0.start < end
                        }
                        let replaced = partialFailure == nil ? requested : Set(programs.map(\.channelID))
                        let previous = cachedServerCatalogs[source.id]
                        let programsChanged = catalog.mergePrograms(
                            programs, replacing: replaced, from: chunkStart, to: end
                        )
                        catalog.pendingGuideChannelIDs.subtract(replaced)
                        let dropped = dropDistantListings(from: &catalog, sourceID: source.id, keeping: Set(globalIDs), playing: model)
                        cachedServerCatalogs[source.id] = catalog
                        if programsChanged
                            || previous?.pendingGuideChannelIDs != catalog.pendingGuideChannelIDs
                            || !dropped.isEmpty {
                            do {
                                try validateCacheBudget()
                                try publishServerGuideBatch(
                                    incoming: programs, replacing: replaced, from: chunkStart, to: end,
                                    dropping: dropped, into: model
                                )
                                commitDroppedListings(dropped, sourceID: source.id)
                            } catch {
                                cachedServerCatalogs[source.id] = previous
                                throw LiveTVServerImportError.invalidGuide
                            }
                        }
                        openTrace("guide.published")
                        if let partialFailure {
                            result = .failed
                            finishServerGuideWindow(window.id, phase: .failed, failure: partialFailure)
                        } else {
                            finishServerGuideWindow(window.id, phase: .loaded, isEmpty: programs.isEmpty)
                        }
                        updateServerStatus(source.id) {
                            $0.programCount = catalog.programCount
                            if partialFailure == nil { $0.lastGuideRefresh = Date() }
                        }
                    } catch {
                        guard activeServerGuideRequests.contains(window.id) else { return .cancelled }
                        guard currentServerRequest(source, request: request, sourceRevision: sourceRevision) else {
                            finishServerGuideWindow(window.id, phase: .idle)
                            return .cancelled
                        }
                        if isCancellation(error) {
                            await guideMotion.waitUntilStill()
                            finishServerGuideWindow(window.id, phase: .idle)
                            return .cancelled
                        }
                        guard acceptServerResult(
                            source, context: context, request: request, sourceRevision: sourceRevision, into: model
                        ) else { return .cancelled }
                        let failure = LiveTVServerImportError.sanitizedGuide(error)
                        result = .failed
                        let accessDenied = failure == .permissionDenied || failure == .subscriptionRequired
                        if accessDenied {
                            cachedServerCatalogs[source.id]?.programs = []
                            cachedServerCatalogs[source.id]?.pendingGuideChannelIDs = []
                            cachedServerCatalogs[source.id]?.discontinuedChannelIDs = []
                            cachedServerCatalogs[source.id]?.openChannelIDs = []
                            try? publishPlaylists(into: model)
                            removeServerGuideWindows(source.id)
                            serverGuideWindows.append(window)
                            activeServerGuideRequests.insert(window.id)
                        }
                        finishServerGuideWindow(window.id, phase: .failed, failure: failure)
                        updateServerStatus(source.id) {
                            $0.programCount = cachedServerCatalogs[source.id]?.programCount ?? 0
                        }
                        if accessDenied { return .failed }
                    }
                }
            }
            await refreshServerDiscontinuedChannels(
                for: source, context: context, request: request, sourceRevision: sourceRevision, into: model,
                afterFetch: true, force: force
            )
        }
        captureServerGuideSnapshot(now: from)
        return result
    }

    private func publishGuidePreview(
        _ rows: [ServerLiveTVProgramme], window: LiveTVServerGuideWindowStatus,
        source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
        request: Int, sourceRevision: Int, into model: LiveTVModel
    ) throws {
        try Task.checkCancellation()
        guard activeServerGuideRequests.contains(window.id),
              acceptServerResult(source, context: context, request: request, sourceRevision: sourceRevision, into: model),
              var catalog = cachedServerCatalogs[source.id] else { throw CancellationError() }
        var blank = Set<String>()
        for id in window.channelIDs {
            let hasOverlap = catalog.programsByChannel[id]?.contains { $0.end > window.from && $0.start < window.to } == true
            if !hasOverlap { blank.insert(id) }
        }
        let programs = try catalog.mapPrograms(rows, source: source).filter {
            blank.contains($0.channelID) && $0.end > window.from && $0.start < window.to
        }
        guard !programs.isEmpty else { return }
        let covered = Set(programs.map(\.channelID))
        let previous = cachedServerCatalogs[source.id]
        guard catalog.mergePrograms(programs, replacing: covered, from: window.from, to: window.to) else { return }
        cachedServerCatalogs[source.id] = catalog
        do {
            try validateCacheBudget()
            try publishServerGuideBatch(
                incoming: programs, replacing: covered, from: window.from, to: window.to,
                dropping: [], into: model
            )
        } catch {
            cachedServerCatalogs[source.id] = previous
            throw LiveTVServerImportError.invalidGuide
        }
        openTrace("guide.previewPublished")
    }

    private func noteServerGuideUse(_ channelIDs: [String]) {
        serverGuideUseCount += 1
        for id in channelIDs { serverGuideUse[id] = serverGuideUseCount }
    }

    private func dropDistantListings(
        from catalog: inout LiveTVServerCatalog, sourceID: String, keeping requested: Set<String>, playing model: LiveTVModel
    ) -> Set<String> {
        guard catalog.programCount > Self.maximumHeldServerListings else { return [] }
        var keeping = requested
        if let playing = model.playingChannelID { keeping.formUnion(model.listingChannelIDs(for: playing)) }
        for window in serverGuideWindows where window.sourceID == sourceID && activeServerGuideRequests.contains(window.id) {
            keeping.formUnion(window.channelIDs)
        }
        var held = 0
        for (id, list) in catalog.programsByChannel where keeping.contains(id) {
            held += list.count
        }
        var dropped = Set<String>()
        let others = catalog.programsByChannel.keys.filter { !keeping.contains($0) }.sorted {
            let (lhs, rhs) = (serverGuideUse[$0, default: 0], serverGuideUse[$1, default: 0])
            return lhs == rhs ? $0 < $1 : lhs > rhs
        }
        for id in others {
            let count = catalog.programsByChannel[id]?.count ?? 0
            if dropped.isEmpty, held + count <= Self.retainedServerListings { held += count } else { dropped.insert(id) }
        }
        guard !dropped.isEmpty else { return [] }
        var airing = Set<String>()
        for id in dropped {
            guard let list = catalog.programsByChannel[id] else { continue }
            if list.contains(where: {
                !LiveTVDiscontinuedChannel.isDiscontinuedProgramme(title: $0.title, description: $0.details?.description)
            }) {
                airing.insert(id)
            }
        }
        dropped = airing
        guard !dropped.isEmpty else { return [] }
        catalog.removePrograms(for: dropped)
        catalog.pendingGuideChannelIDs.formUnion(dropped)
        return dropped
    }

    private func commitDroppedListings(_ dropped: Set<String>, sourceID: String) {
        guard !dropped.isEmpty else { return }
        for id in dropped { serverGuideUse[id] = nil }
        serverGuideWindows = serverGuideWindows.compactMap { window in
            guard window.sourceID == sourceID, window.channelIDs.contains(where: dropped.contains) else { return window }
            var window = window
            window.channelIDs.removeAll { dropped.contains($0) }
            return window.channelIDs.isEmpty ? nil : window
        }
    }

    func syncIndexedDiscontinuedChannels(into model: LiveTVModel) {
        let catalogs = serverSources.filter(\.source.isEnabled).compactMap { cachedServerCatalogs[$0.id] }
        model.setIndexedDiscontinuedChannelIDs(
            standaloneDiscontinuedChannelIDs.union(catalogs.flatMap(\.discontinuedChannelIDs)),
            open: Set(catalogs.flatMap(\.openChannelIDs))
        )
    }

    func refreshServerDiscontinuedChannels(
        for source: LiveTVServerSource, context: LiveTVAuthorizedServerProvider,
        request: Int, sourceRevision: Int, into model: LiveTVModel, afterFetch: Bool = true, force: Bool = true
    ) async {
        guard currentServerRequest(source, request: request, sourceRevision: sourceRevision),
              !Task.isCancelled else { return }
        let check = "\(source.id)|\(sourceRevision)|\(afterFetch)"
        if !force, let last = discontinuedChecks[check], (0..<60).contains(guideClock().timeIntervalSince(last)) { return }
        discontinuedChecks[check] = guideClock()
        guard let closures = try? await context.provider.cachedLiveTVChannelClosures(at: model.now) else { return }
        guard !Task.isCancelled,
              acceptServerResult(source, context: context, request: request, sourceRevision: sourceRevision, into: model),
              var catalog = cachedServerCatalogs[source.id] else { return }
        func globalIDs(_ nativeIDs: Set<String>) -> Set<String> {
            Set(nativeIDs.compactMap { nativeID -> String? in
                let id = LiveTVServerCatalog.channelID(source: source, nativeID: nativeID)
                return catalog.references[id] != nil ? id : nil
            })
        }
        let (closed, open) = (globalIDs(closures.closed), globalIDs(closures.open))
        guard catalog.discontinuedChannelIDs != closed || catalog.openChannelIDs != open else { return }
        catalog.discontinuedChannelIDs = closed
        catalog.openChannelIDs = open
        cachedServerCatalogs[source.id] = catalog
        syncIndexedDiscontinuedChannels(into: model)
    }

    func captureServerGuideSnapshot(now: Date) {
        guard let directory = LiveTVGuideSnapshotWriter.launchDirectory(),
              LiveTVGuideSnapshotWriter.beginCapture() else { return }
        let providers = configuration.servers.filter(\.isEnabled).compactMap { authorizedContext(for: $0)?.provider }
        let held = cachedServerCatalogs.values.flatMap(\.programs)
        let channels = cachedServerCatalogs.values.flatMap(\.channels)
        let references = serverChannelReferences
        let lineupIsComplete = !cachedServerCatalogs.values.contains(where: \.isProvisional)
        Task.detached(priority: .utility) {
            defer { LiveTVGuideSnapshotWriter.endCapture() }
            for provider in providers {
                guard let records = await LiveTVGuideSnapshotWriter.captureGuide(from: provider, now: now, directory: directory)
                else { continue }
                let extraRecords = try? await provider.liveTVExtraGuideSnapshotRecords(
                    from: now, to: now.addingTimeInterval(LiveTVGuideSnapshot.guideWindow)
                )
                if let line = LiveTVGuideCoverage.logLine(channels: channels, records: records, extraRecords: extraRecords) {
                    LiveTVDiagnosticLog.notice(line)
                }
                await LiveTVEPGProbe.run(
                    provider: provider, channels: channels, lineupIsComplete: lineupIsComplete, records: records, references: references)
                return
            }
            LiveTVGuideSnapshotWriter.writeGuide(guideChannels: [:], programmes: held, now: now, directory: directory)
        }
    }

    public func serverGuideState(channelID: String, from: Date, to: Date) -> LiveTVGuideGapState {
        guard from.timeIntervalSince1970.isFinite, to.timeIntervalSince1970.isFinite, from < to else {
            return .failed
        }
        guard let reference = serverChannelReferences[channelID],
              let status = serverSources.first(where: { $0.id == reference.sourceID }) else { return .unrequested }
        if status.failure != nil || status.guideFailure == .permissionDenied
            || status.guideFailure == .subscriptionRequired { return .failed }
        if status.availability?.supportsGuide == false { return .disabled }
        var state = LiveTVGuideGapState.noListings
        for phase in serverGuideCoveragePhases(channelID: channelID, from: from, to: to) {
            switch phase {
            case .loading: return .loading
            case .failed: state = .failed
            case .idle, nil:
                if state != .failed { state = .unrequested }
            case .loaded: break
            }
        }
        return state
    }

    private func serverGuideCoveragePhases(
        channelID: String, from: Date, to: Date, validatedAt: Date? = nil
    ) -> [LiveTVImportPhase?] {
        guard let reference = serverChannelReferences[channelID] else { return [nil] }
        let windows = serverGuideWindows(covering: channelID).filter {
            $0.sourceID == reference.sourceID && $0.from < to && $0.to > from
        }
        let boundaries = Set([from, to] + windows.flatMap { [max(from, $0.from), min(to, $0.to)] }).sorted()
        return zip(boundaries, boundaries.dropFirst()).map { start, end in
            guard let window = windows.last(where: { $0.from <= start && $0.to >= end }) else { return nil }
            let lifetime = window.isEmpty ? XMLTVGuideCacheMetadata.emptyResultMaximumAge : XMLTVGuideCacheMetadata.maximumAge
            if let validatedAt, window.phase == .loaded,
               let refreshed = window.lastRefresh,
               (validatedAt < refreshed || validatedAt.timeIntervalSince(refreshed) >= lifetime) {
                return nil
            }
            return window.phase
        }
    }

    public func gapState(
        for channel: LiveTVChannel, from: Date, to: Date
    ) -> LiveTVGuideGapState {
        if serverChannelReferences[channel.id] != nil {
            return serverGuideState(channelID: channel.id, from: from, to: to)
        }
        return gapState(for: channel)
    }

    func cancelServerGuideRequests(sourceID: String? = nil) {
        for index in serverGuideWindows.indices where activeServerGuideRequests.contains(serverGuideWindows[index].id)
            && (sourceID == nil || serverGuideWindows[index].sourceID == sourceID) {
            serverGuideWindows[index].phase = serverGuideWindows[index].lastRefresh == nil ? .idle : .loaded
            serverGuideWindows[index].failure = nil
            activeServerGuideRequests.remove(serverGuideWindows[index].id)
        }
    }

    func removeServerGuideWindows(_ sourceID: String) {
        for window in serverGuideWindows where window.sourceID == sourceID {
            activeServerGuideRequests.remove(window.id)
        }
        serverGuideWindows.removeAll { $0.sourceID == sourceID }
    }

    func retainServerGuideChannels(_ channelIDs: Set<String>, sourceID: String) {
        let removed = Set(serverGuideWindows.filter {
            $0.sourceID == sourceID && !channelIDs.isSuperset(of: $0.channelIDs)
        }.map(\.id))
        guard !removed.isEmpty else { return }
        activeServerGuideRequests.subtract(removed)
        serverGuideWindows.removeAll { removed.contains($0.id) }
        updateServerGuidePhase(sourceID)
    }

    private func beginServerGuideWindow(
        sourceID: String, channelIDs: [String], from: Date, to: Date
    ) -> LiveTVServerGuideWindowStatus {
        let orderedIDs = channelIDs.sorted()
        let requested = Set(orderedIDs)
        let previous = serverGuideWindows.last {
            $0.sourceID == sourceID && $0.channelIDs == orderedIDs && $0.from == from && $0.to == to
        }
        for index in serverGuideWindows.indices {
            let old = serverGuideWindows[index]
            guard old.sourceID == sourceID, old.from < to, old.to > from,
                  !requested.isDisjoint(with: old.channelIDs), activeServerGuideRequests.contains(old.id) else { continue }
            activeServerGuideRequests.remove(old.id)
            serverGuideWindows[index].phase = old.lastRefresh == nil ? .idle : .loaded
        }
        if let previous { serverGuideWindows.removeAll { $0.id == previous.id } }
        var window = LiveTVServerGuideWindowStatus(
            sourceID: sourceID, channelIDs: orderedIDs, from: from, to: to, lastRefresh: previous?.lastRefresh
        )
        window.isEmpty = previous?.isEmpty ?? false
        window.phase = .loading
        serverGuideWindows.append(window)
        activeServerGuideRequests.insert(window.id)
        while serverGuideWindows.count > Self.maximumServerGuideWindows {
            let evicted = serverGuideWindows.removeFirst()
            activeServerGuideRequests.remove(evicted.id)
            updateServerGuidePhase(evicted.sourceID)
        }
        updateServerStatus(sourceID) { $0.guidePhase = .loading; $0.guideFailure = nil }
        return window
    }

    private func finishServerGuideWindow(
        _ id: UUID, phase: LiveTVImportPhase, failure: LiveTVServerImportError? = nil, isEmpty: Bool = false
    ) {
        activeServerGuideRequests.remove(id)
        guard let index = serverGuideWindows.firstIndex(where: { $0.id == id }) else { return }
        serverGuideWindows[index].phase = phase == .idle && serverGuideWindows[index].lastRefresh != nil
            ? .loaded : phase
        serverGuideWindows[index].failure = failure
        if phase == .loaded {
            serverGuideWindows[index].lastRefresh = guideClock()
            serverGuideWindows[index].isEmpty = isEmpty
        }
        updateServerGuidePhase(serverGuideWindows[index].sourceID)
    }

    private func updateServerGuidePhase(_ sourceID: String) {
        let windows = serverGuideWindows.filter { $0.sourceID == sourceID }
        let latest = windows.last
        updateServerStatus(sourceID) {
            $0.guidePhase = windows.contains(where: { $0.phase == .loading }) ? .loading : latest?.phase ?? .idle
            $0.guideFailure = latest?.failure
        }
    }
}
