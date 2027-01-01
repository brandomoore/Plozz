#if os(iOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

typealias LiveTVBrowseFocus = LiveTVGuideFocusTarget

struct LiveTVBrowser: View {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    @Binding var selectedID: String?
    @Binding var selectedRowID: LiveTVGuideRowID?
    @Binding var railActive: Bool
    @Binding var focusedProgram: LiveTVProgram?
    @Binding var hasFocus: Bool
    let topRequest: Int
    let nowRequest: Int
    @Binding var guideOffset: TimeInterval
    @Binding var timeAnchor: Date
    @Binding var timelineOffset: CGFloat
    let restoreFocusRequest: Int
    let isPresented: Bool
    let isRestoringFocus: Bool
    let restoresPlaybackFocus: Bool
    let watchOrigin: LiveTVGuideRowID?
    let focusRestored: (Int) -> Void
    let tune: (LiveTVGuideRowID) -> Void
    let details: (LiveTVProgram) -> Void
    var replay: ((LiveTVProgram) -> Void)? = nil
    let openControls: () -> Void
    let openSources: () -> Void
    let openGuideTime: () -> Void
    let openToolbar: (() -> Void)?
    let isLoading: Bool
    let loadFailed: Bool
    let reload: () -> Void
    var openChannelManagement: (() -> Void)?
    var hideChannel: ((LiveTVChannel, LiveTVGuideRowID) -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectedChannelIDs: Set<String> = []
    var libraryCatalog: LiveTVLibraryCatalogRevision?
    var loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var leadingExit: (() -> Void)?
    var isEmbeddedInPlayer = false
    var previewChannel: ((LiveTVGuideRowID) -> Void)?
    @State private var scrollID: LiveTVGuideRowID?
    @State private var pendingFocus: LiveTVBrowseFocus?
    @State private var restorationFallback: LiveTVBrowseFocus?
    @State private var lastFocused: LiveTVBrowseFocus?
    @State private var confirmedFocus: LiveTVBrowseFocus?
    @State private var mountedRows = Set<LiveTVGuideRowID>()
    @State private var restrictDirectionalEntry = true
    @State private var usesNativeSpatialNavigation = false
    @State private var guideHours = Self.initialGuideHours
    @State private var guideWidth: CGFloat = 0
    @State private var timeline = LiveTVTimelineScroll()
    @State private var appliedPreparationRevision = 0
    @State private var serverGuideWork = LiveTVServerGuideWork()
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    @State private var uikitGuide = UIKitGuideControllerHandle()
    @FocusState private var recoveryFocused: Bool
    @FocusState private var guideContainerFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        let cachedWindowRequest = cachedGuideRequest
        let generatedWindowRequest = libraryGuideRequest
        let preparationRevision = guidePreparation?.completionRevision ?? 0
        let desired = serverGuideRequest.map {
            LiveTVServerGuideWork.Request(window: $0, preparationRevision: preparationRevision)
        }
        let scheduled = serverGuideWork.scheduled
        GeometryReader { geometry in
            let focusReturnTarget = returnTarget
            let showsUIKitGrid = !isLoading && !model.visibleChannels.isEmpty
            VStack(spacing: LiveTVLayout.rulerGap) {
                if !showsUIKitGrid, (!model.guideChannels.isEmpty || isLoading) {
                    if geometry.size.width > 0 {
                        LiveTVTimelineReader(timeline: timeline) { offset in
                            LiveTVTimeRuler(
                                start: guideStart, now: model.now, width: geometry.size.width,
                                timelineOffset: offset, section: currentSection,
                                showsNowMarker: !isLoading, isLoading: isLoading, span: guideSpan
                            )
                        }
                        .liveTVFocusGate(railActive || isRestoringFocus)
                    } else {
                        LiveTVGuideSectionLabel(section: currentSection)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if isLoading {
                    LiveTVGuideSkeletonRows(width: geometry.size.width)
                } else if model.channels.isEmpty && loadFailed {
                    ContentUnavailableView {
                        Label("Channels unavailable", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Check your connection or open TV Sources to review what needs attention.")
                    } actions: {
                        Button("Retry", action: reload).buttonStyle(LiveTVButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(LiveTVButtonStyle())
                    }
                } else if model.channels.isEmpty {
                    ContentUnavailableView {
                        Label("No channels available", systemImage: "antenna.radiowaves.left.and.right")
                    } description: {
                        Text("Your enabled sources haven't provided any channels. Open TV Sources to check their status or add another source.")
                    } actions: {
                        Button("Refresh channels", action: reload).buttonStyle(LiveTVButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(LiveTVButtonStyle())
                    }
                } else if allChannelsHidden {
                    ContentUnavailableView {
                        Label("All channels are hidden", systemImage: "eye.slash")
                    } description: {
                        Text("Your channels are still saved. Review Hidden channels to show them again.")
                    } actions: {
                        if let openChannelManagement {
                            Button("Manage channels", action: openChannelManagement)
                                .buttonStyle(LiveTVButtonStyle())
                                .focused($recoveryFocused)
                        }
                    }
                } else if model.visibleChannels.isEmpty {
                    ContentUnavailableView {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Label("Loading guide listings", systemImage: "calendar")
                        } else {
                            Label("No matching channels", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    } description: {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Text("Matching channels appear as each guide source loads. Clear filters to browse all channels now.")
                        } else {
                            Text("Try another search or clear your filters.")
                        }
                    } actions: {
                        Button("Clear filters") { model.resetFilters() }
                            .buttonStyle(LiveTVButtonStyle(surface: .guide))
                            .focusEffectDisabled()
                    }
                } else {
                    let gatesFocus = (railActive && restrictDirectionalEntry)
                        || isRestoringFocus || requiresContentFocusHandoff
                    let firstSection = model.guideChannels.first?.section
                    let backAtCurrentTime: (() -> Void)? = (openToolbar ?? leadingExit).map { action in
                        { if !isRestoringFocus { action() } }
                    }
                    LiveTVUIKitGuide(
                        rows: model.guideRowIDs,
                        start: guideStart,
                        now: model.now,
                        span: guideSpan,
                        showsNowMarker: !isLoading,
                        isLoadingRuler: isLoading,
                        isOffsetFromNow: guideOffset != 0,
                        returnTarget: focusReturnTarget,
                        externalTimelineOffset: timelineOffset,
                        handle: uikitGuide,
                        actions: UIKitGuideActions(
                            tune: tune,
                            details: details,
                            replay: selectionAction == nil ? replay : nil,
                            toggleFavorite: { model.toggleFavoriteWithFeedback($0) },
                            openControls: openControls,
                            openSources: openSources,
                            openGuideTime: openGuideTime,
                            openLibraryItem: openLibraryItem,
                            hideChannel: hideChannel,
                            goToTop: { goToTop(scrollTo: uikitGuide.scrollTo) },
                            goToNow: goToNow,
                            selectForPreview: previewChannel,
                            focusChanged: confirmFocus,
                            horizontalNavigation: useNativeNavigation,
                            leadingExit: leadingExit,
                            onBackAtCurrentTime: backAtCurrentTime,
                            timelineMoved: { offset in
                                timeline.offset = offset
                                Self.extendGuideIfNeeded(at: offset, width: guideWidth, hours: $guideHours)
                            },
                            timelineSettled: { offset in
                                timelineOffset = offset
                            },
                            visibleTopRowChanged: { row in
                                if scrollID != row { scrollID = row }
                            },
                            mountedRowsChanged: { row, mounted in
                                if mounted {
                                    mountedRows.insert(row)
                                    completePendingFocus(row)
                                } else {
                                    mountedRows.remove(row)
                                }
                            }
                        ),
                        snapshot: { row in
                            model.guideEntry(for: row).map { entry in
                                UIKitGuideRowSnapshot(
                                    rowID: row,
                                    channel: entry.channel,
                                    section: entry.section,
                                    showsSectionHeader: entry.startsSection && entry.section != firstSection,
                                    programs: model.programs(for: row.channelID, from: guideStart, hours: guideHours),
                                    favorite: model.favoriteIDs.contains(row.channelID),
                                    playing: model.playingChannelID == row.channelID,
                                    gapState: imports.gapState(
                                        for: entry.channel, from: dataRange.start, to: dataRange.end),
                                    selectionAction: selectionAction,
                                    selectionMarked: selectedChannelIDs.contains(row.channelID),
                                    canHide: hideChannel != nil,
                                    canOfferReplay: selectionAction == nil && replay != nil,
                                    gatesFocus: gatesFocus,
                                    returnTarget: gatesFocus && focusReturnTarget?.rowID == row ? focusReturnTarget : nil,
                                    focusPolicy: rowFocusPolicy(for: row),
                                    selectedTarget: touchSelection,
                                    start: guideStart,
                                    span: guideSpan,
                                    now: model.now
                                )
                            }
                        }
                    )
                    .focused($guideContainerFocused)
                    .onChange(of: topRequest) { _, _ in
                        goToTop(scrollTo: uikitGuide.scrollTo, movesFocus: !railActive)
                    }
                    .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                        await restoreFocus(scrollTo: uikitGuide.scrollTo)
                    }
                }
            }
            .onChange(of: geometry.size.width, initial: true) { old, new in
                guideWidth = new
                timeline.pageWidth = LiveTVLayout.timelineWidth(for: new)
                timeline.pageSeconds = LiveTVLayout.viewportSeconds(for: new)
                let seconds = (old > 0 ? timeline.offset : timelineOffset)
                    / LiveTVLayout.timelineX(1, for: old > 0 ? old : new)
                let adjustedOffset = max(0, LiveTVLayout.timelineX(seconds.isFinite ? seconds : 0, for: new))
                guideHours = max(guideHours, LiveTVLayout.hoursCoveringTimelineOffset(adjustedOffset, for: new))
                setTimelineOffset(min(
                    LiveTVLayout.maximumTimelineOffset(for: new, span: guideSpan),
                    adjustedOffset
                ))
            }
        }
        .onAppear {
            let committed = $timelineOffset
            let hours = $guideHours
            let width = $guideWidth
            timeline.settled = { committed.wrappedValue = $0 }
            timeline.moved = { Self.extendGuideIfNeeded(at: $0, width: width.wrappedValue, hours: hours) }
        }
        .onDisappear {
            timeline.stop()
        }
        .onChange(of: guideStart) { _, _ in
            guideHours = LiveTVLayout.hoursCoveringTimelineOffset(timelineOffset, for: guideWidth)
        }
        .onChange(of: timelineOffset, initial: true) { _, value in
            if abs(timeline.offset - value) >= 1 {
                guideHours = max(guideHours, LiveTVLayout.hoursCoveringTimelineOffset(value, for: guideWidth))
                timeline.offset = value
                uikitGuide.setTimelineOffset(value)
            }
        }
        #if os(tvOS)
        .padding([.horizontal, .top], isEmbeddedInPlayer ? LiveTVLayout.guideInset : LiveTVLayout.sectionGap)
        .padding(.bottom, isEmbeddedInPlayer ? LiveTVLayout.guideInset : 0)
        .background {
            if isEmbeddedInPlayer {
                LiveTVGuideSurface()
            }
        }
        #else
        .padding(.leading, LiveTVLayout.guideInset)
        .padding(.top, isEmbeddedInPlayer ? 0 : LiveTVLayout.guideInset)
        .padding(.trailing, LiveTVLayout.guideTrailingInset)
        .background {
            if !isEmbeddedInPlayer { LiveTVGuideSurface() }
        }
        .clipShape(LiveTVLayout.guideShape)
        #endif
        #if os(tvOS)
        .focusSection()
        .onExitCommand(perform: {
            guard !isRestoringFocus else { return }
            if guideOffset != 0 || timeline.offset > 1 || (focusedProgram.map { $0.start > model.now } ?? false) {
                goToNow()
            } else if let openToolbar {
                openToolbar()
            } else if let leadingExit {
                leadingExit()
            }
        })
        #endif
        .onChange(of: confirmedFocus, initial: true) { _, target in
            hasFocus = target != nil
            if let target {
                if pendingFocus == target { pendingFocus = nil }
                switch target {
                case .channel, .channelContent:
                    focusedProgram = nil
                case .program(let channelID, let programID, _):
                    let program = model.programs(for: channelID, from: guideStart, hours: guideHours)
                        .first { $0.id == programID }
                    focusedProgram = program
                    if let program, guideWidth > 0 {
                        let endOffset = LiveTVLayout.timelineX(
                            program.end.timeIntervalSince(guideStart), for: guideWidth
                        )
                        Self.extendGuideIfNeeded(at: endOffset, width: guideWidth, hours: $guideHours)
                    }
                }
                selectedID = target.channelID
                selectedRowID = target.rowID
                lastFocused = target
                restrictDirectionalEntry = true
                railActive = false
                if isRestoringFocus, target == returnTarget {
                    if restoresPlaybackFocus { resetTimelineToNow() }
                    focusRestored(restoreFocusRequest)
                }
            }
        }
        #if os(iOS)
        .onChange(of: selectedRowID) { _, row in
            guard row != confirmedFocus?.rowID else { return }
            scrollID = row
            if let row { uikitGuide.scrollTo(row, anchor: .center) }
        }
        #endif
        .onChange(of: nowRequest) { _, _ in goToNow() }
        .onChange(of: model.catalogRevision) { _, _ in
            guard let selected = focusedProgram else { return }
            focusedProgram = model.programs(for: selected.channelID, from: guideStart, hours: guideHours)
                .first { $0.id == selected.id }
        }
        .onChange(of: isRestoringFocus) { _, restoring in
            if !restoring { restorationFallback = nil }
            if restoring, restorationTarget == nil {
                focusRestored(restoreFocusRequest)
            }
        }
        .onChange(of: restoreFocusRequest) { _, request in
            guard isPresented, !isLoading, model.channels.isEmpty else { return }
            recoveryFocused = true
            railActive = false
            focusRestored(request)
        }
        .onChange(of: model.guideChannelsRevision) { _, _ in
            let rows = model.guideChannels
            if rows.isEmpty, isRestoringFocus {
                focusRestored(restoreFocusRequest)
            }
            if selectedRowID.flatMap({ model.guideEntry(for: $0) }) == nil {
                focusedProgram = nil
                let replacement = selectedID.flatMap { model.guideRow(for: $0) } ?? rows.first?.id
                selectedRowID = replacement
                selectedID = replacement?.channelID
                scrollID = replacement
                lastFocused = replacement.map {
                    .defaultContent(in: model, row: $0, from: guideStart, hours: guideHours)
                }
                if hasFocus, !isRestoringFocus {
                    pendingFocus = lastFocused
                    if let target = lastFocused {
                        requestGuideFocus(target)
                    }
                }
            }
        }
        .onChange(of: browseReturnTarget) { _, target in
            guard requiresContentFocusHandoff, let target else { return }
            pendingFocus = target
            requestGuideFocus(target)
        }
        .onChange(of: desired, initial: true) { _, request in serverGuideWork.update(request) }
        .task(id: scheduled) {
            guard let scheduled else { return }
            try? await LiveTVTimer.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, serverGuideWork.begin(scheduled) else { return }
            let guideRequest = scheduled.window
            var blockStart = guideRequest.from
            let force = appliedPreparationRevision != scheduled.preparationRevision
            while blockStart < guideRequest.to, !Task.isCancelled {
                let blockEnd = min(guideRequest.to, blockStart.addingTimeInterval(Self.guideStepSeconds))
                await imports.reloadServerGuides(
                    channelIDs: guideRequest.channels.map(\.id),
                    from: blockStart, to: blockEnd, into: model, force: force
                )
                blockStart = blockEnd
                if serverGuideWork.latest != scheduled { break }
            }
            guard !Task.isCancelled else { return }
            if blockStart == guideRequest.to { appliedPreparationRevision = scheduled.preparationRevision }
            serverGuideWork.finish(scheduled)
        }
        .task(id: cachedWindowRequest) {
            guard let cachedWindowRequest else { return }
            do {
                try await LiveTVTimer.sleep(for: .milliseconds(250))
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected guide window delay failure")
                return
            }
            guard !Task.isCancelled else { return }
            await imports.loadGuideWindow(
                channelIDs: cachedWindowRequest.channelIDs,
                range: cachedWindowRequest.range, into: model
            )
        }
        .task(id: generatedWindowRequest) {
            guard let generatedWindowRequest else { return }
            do {
                try await LiveTVTimer.sleep(for: .milliseconds(250))
            } catch is CancellationError {
                return
            } catch {
                assertionFailure("Unexpected library guide delay failure")
                return
            }
            guard !Task.isCancelled else { return }
            loadLibraryGuide?(generatedWindowRequest.channelIDs, generatedWindowRequest.range)
        }
        .onDisappear {
            hasFocus = false
            serverGuideWork.update(nil)
        }
    }

    private func rowFocusPolicy(for row: LiveTVGuideRowID) -> LiveTVGuideRowFocusPolicy {
        let native: Bool
        #if os(tvOS)
        native = usesNativeSpatialNavigation || voiceOver
        #else
        native = true
        #endif
        return LiveTVGuideRowFocusPolicy(
            entryTarget: .defaultContent(in: model, row: row, from: guideStart, hours: guideHours),
            isActiveRow: selectedRowID == row,
            usesNativeNavigation: native
        )
    }

    private func useNativeNavigation() {
        #if os(tvOS)
        guard !isRestoringFocus, !usesNativeSpatialNavigation,
              !DetailTransitionNavigation.isNavigationInputSuppressed else { return }
        usesNativeSpatialNavigation = true
        #endif
    }

    private var serverGuideRequest: LiveTVServerGuideRequest? {
        guard isPresented, scenePhase == .active else { return nil }
        let guideSources = Set(imports.serverSources.filter {
            $0.source.isEnabled && $0.availability?.supportsGuide == true
                && $0.guideFailure != .permissionDenied
        }.map(\.id))
        guard !guideSources.isEmpty else { return nil }
        return LiveTVServerGuideRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            references: imports.serverChannelReferences, enabledSourceIDs: guideSources,
            from: dataRange.start, to: dataRange.end,
            catalogRefreshes: Dictionary(uniqueKeysWithValues: imports.serverSources.compactMap { source in
                source.lastRefresh.map { (source.id, $0) }
            })
        )
    }

    private var guideStart: Date {
        timeAnchor.addingTimeInterval(guideOffset)
    }

    private var guideAnchorIndex: Int? {
        model.guideRowIndex(near: scrollID ?? confirmedFocus?.rowID ?? selectedRowID)
    }

    private var cachedGuideRequest: LiveTVGuideWindowRequest? {
        guard isPresented, scenePhase == .active, imports.supportsDurableCatalog else { return nil }
        return LiveTVGuideWindowRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            from: dataRange.start, to: dataRange.end,
            sources: imports.guideSources, enabledSourceIDs: imports.enabledSourceIDs,
            mappings: imports.mappingOverrides
        )
    }

    private var libraryGuideRequest: LiveTVLibraryGuideRequest? {
        guard isPresented, scenePhase == .active, let libraryCatalog, !libraryCatalog.channels.isEmpty else { return nil }
        return LiveTVLibraryGuideRequest(
            catalog: libraryCatalog, rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            from: dataRange.start, to: dataRange.end
        )
    }

    private var dataRange: DateInterval {
        let step = Self.guideStepSeconds
        let end = guideStart.addingTimeInterval(guideSpan)
        let first = guideStart.addingTimeInterval(Double(max(0, timeline.block - 1)) * step)
        let last = min(end, guideStart.addingTimeInterval(Double(timeline.block + 2) * step))
        return DateInterval(start: min(first, last), end: last)
    }

    private var allChannelsHidden: Bool {
        guard model.visibleChannels.isEmpty else { return false }
        let hidden = model.effectiveHiddenChannelIDs
        return !model.channels.isEmpty && model.channels.allSatisfy { hidden.contains($0.id) }
    }

    private var currentSection: LiveTVGuideSection {
        scrollID.flatMap { model.guideEntry(for: $0)?.section }
            ?? model.guideChannels.first?.section ?? .channels
    }

    private var returnTarget: LiveTVBrowseFocus? {
        if isRestoringFocus { return restorationFallback ?? restorationTarget }
        return browseReturnTarget
    }

    private var browseReturnTarget: LiveTVBrowseFocus? {
        if let lastFocused, lastFocused.rowID == selectedRowID,
           lastFocused.isAvailable(in: model, from: guideStart, hours: guideHours) {
            return lastFocused
        }
        let row = selectedID.flatMap {
            model.guideRow(for: $0, preferring: selectedRowID?.section)
        } ?? model.guideChannels.first?.id
        return row.map { .defaultContent(in: model, row: $0, from: guideStart, hours: guideHours) }
    }

    private var requiresContentFocusHandoff: Bool {
        guard isPresented, !railActive, !isRestoringFocus, let lastFocused,
              lastFocused.rowID == selectedRowID else { return false }
        return !lastFocused.isAvailable(in: model, from: guideStart, hours: guideHours)
    }

    private var restorationTarget: LiveTVBrowseFocus? {
        restoresPlaybackFocus ? playbackReturnTarget : browseReturnTarget
    }

    private var playbackReturnTarget: LiveTVBrowseFocus? {
        .returningToPlayback(
            in: model, selectedChannelID: selectedID, originRow: watchOrigin,
            hours: Self.initialGuideHours
        )
    }

    private func requestGuideFocus(_ target: LiveTVBrowseFocus) {
        uikitGuide.requestFocus(target)
        #if os(tvOS)
        if !guideContainerFocused {
            guideContainerFocused = true
        }
        #endif
    }

    private func completePendingFocus(_ id: LiveTVGuideRowID) {
        guard !isRestoringFocus, let pending = pendingFocus, pending.rowID == id else { return }
        requestGuideFocus(pending)
        pendingFocus = nil
    }

    private var touchSelection: LiveTVBrowseFocus? {
        #if os(iOS)
        confirmedFocus
        #else
        nil
        #endif
    }

    private func confirmFocus(_ target: LiveTVBrowseFocus, _ isFocused: Bool) {
        if isFocused { confirmedFocus = target }
        else if confirmedFocus == target { confirmedFocus = nil }
    }

    private func restoreFocus(scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void) async {
        guard isPresented, isRestoringFocus else { return }
        let request = restoreFocusRequest
        if restoresPlaybackFocus { resetTimelineToNow() }
        guard let target = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        pendingFocus = nil
        restorationFallback = nil
        scrollTo(target.rowID, .center)
        if reduceMotion { await Task.yield() }
        else { try? await LiveTVTimer.sleep(for: .milliseconds(340)) }
        guard !Task.isCancelled else { return }
        guard let latestTarget = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        if latestTarget.rowID != target.rowID {
            scrollTo(latestTarget.rowID, .center)
        }
        await waitForRow(latestTarget.rowID)
        guard !Task.isCancelled else { return }
        requestGuideFocus(latestTarget)
        await waitForFocus(latestTarget)
        guard !Task.isCancelled else { return }
        if confirmedFocus == latestTarget {
            focusRestored(request)
            return
        }
        let fallback = LiveTVBrowseFocus.channel(latestTarget.channelID, section: latestTarget.rowID.section)
        restorationFallback = fallback
        scrollTo(latestTarget.rowID, .center)
        await Task.yield()
        guard !Task.isCancelled else { return }
        HandoffDiagnostics.emit("LIVE_TV event=guideFocusFallback kind=channel")
        requestGuideFocus(fallback)
        await waitForFocus(fallback)
        guard !Task.isCancelled else { return }
        if confirmedFocus != fallback {
            HandoffDiagnostics.emit("LIVE_TV event=guideFocusRestore result=unconfirmed")
            restrictDirectionalEntry = false
        }
        railActive = false
        focusRestored(request)
    }

    private func waitForRow(_ row: LiveTVGuideRowID) async {
        for _ in 0..<10 {
            guard !Task.isCancelled, !mountedRows.contains(row) else { return }
            try? await LiveTVTimer.sleep(for: .milliseconds(50))
        }
    }

    private func waitForFocus(_ target: LiveTVBrowseFocus) async {
        for _ in 0..<8 {
            guard !Task.isCancelled, confirmedFocus != target else { return }
            try? await LiveTVTimer.sleep(for: .milliseconds(50))
        }
    }

    private static let initialGuideHours = Int(LiveTVLayout.timelineSpanSeconds / 3_600)
    private static let guideStepSeconds = LiveTVLayout.timelineSpanSeconds

    private var guideSpan: TimeInterval { TimeInterval(guideHours) * 3_600 }

    private static func extendGuideIfNeeded(at offset: CGFloat, width: CGFloat, hours: Binding<Int>) {
        let span = TimeInterval(hours.wrappedValue) * 3_600
        guard width > 0, span < LiveTVLayout.maximumTimelineSpanSeconds else { return }
        let remaining = LiveTVLayout.maximumTimelineOffset(for: width, span: span) - offset
        guard remaining <= LiveTVLayout.timelineWidth(for: width) else { return }
        hours.wrappedValue = min(
            Int(LiveTVLayout.maximumTimelineSpanSeconds / 3_600),
            hours.wrappedValue + Int(Self.guideStepSeconds / 3_600))
    }

    private func setTimelineOffset(_ offset: CGFloat) {
        timeline.offset = offset
        timelineOffset = offset
        uikitGuide.setTimelineOffset(offset)
    }

    private func resetTimelineToNow() {
        usesNativeSpatialNavigation = false
        timeAnchor = LiveTVImportModel.guideStart(at: model.now)
        guideOffset = 0
        guideHours = Self.initialGuideHours
        setTimelineOffset(0)
    }

    private func goToNow() {
        resetTimelineToNow()
        if let row = selectedRowID, model.guideEntry(for: row) != nil {
            let target = LiveTVBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
            lastFocused = target
            pendingFocus = target
            requestGuideFocus(target)
        }
    }

    private func goToTop(scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void, movesFocus: Bool = true) {
        guard let first = model.guideChannels.first else { return }
        selectedID = first.channel.id
        selectedRowID = first.id
        focusedProgram = nil
        scrollTo(first.id, .top)
        if movesFocus {
            railActive = false
            let target = LiveTVBrowseFocus.defaultContent(in: model, row: first.id, from: guideStart, hours: guideHours)
            pendingFocus = target
            requestGuideFocus(target)
        }
    }
}

struct LiveTVGuideSectionLabel: View {
    let section: LiveTVGuideSection
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .caption) private var fontSize = LiveTVLayout.sectionFontSize

    var body: some View {
        Text(section.title)
            .font(PlozzTypography.font(size: fontSize, weight: .medium))
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, LiveTVLayout.rowInset)
            #if os(tvOS)
            .frame(height: LiveTVLayout.guideSectionLabelHeight(fontSize: fontSize), alignment: .leading)
            #else
            .frame(minHeight: LiveTVLayout.sectionLabelHeight, alignment: .leading)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

struct LiveTVTimeRuler: View {
    let start: Date
    let now: Date
    let width: CGFloat
    let timelineOffset: CGFloat
    let section: LiveTVGuideSection
    let showsNowMarker: Bool
    var isLoading = false
    var span: TimeInterval = LiveTVLayout.timelineSpanSeconds
    @Environment(\.themePalette) private var palette
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = LiveTVLayout.rulerHeight

    var body: some View {
        HStack(alignment: .center, spacing: LiveTVLayout.columnGap) {
            Group {
                if isLoading {
                    LiveTVSkeletonText(font: .caption, fraction: 0.6)
                        .padding(.horizontal, LiveTVLayout.rowInset)
                        .frame(height: height)
                } else {
                    LiveTVGuideSectionLabel(section: section)
                }
            }
            .frame(width: LiveTVLayout.stationWidth(for: width), alignment: .leading)
            GeometryReader { geometry in
                let tickWidth = geometry.size.width * 1_800 / LiveTVLayout.viewportSeconds(for: width)
                let ticks = visibleTicks(tickWidth: tickWidth)
                HStack(spacing: 0) {
                    Color.clear.frame(width: CGFloat(ticks.lowerBound) * tickWidth)
                    ForEach(ticks, id: \.self) { tick in
                        let time = start.addingTimeInterval(TimeInterval(tick * 1_800))
                        Text(time, format: calendar.startOfDay(for: time) == time
                            ? .dateTime.weekday(.abbreviated).hour().minute()
                            : .dateTime.hour().minute())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            #if os(iOS)
                            .padding(.leading, LiveTVLayout.rowInset)
                            #endif
                            .frame(width: tickWidth, alignment: .leading)
                    }
                }
                .frame(height: height)
                .offset(x: -timelineOffset)
            }
            .frame(height: height)
            .horizontalEdgeFadeMask(
                fadeWidth: LiveTVLayout.horizontalFade,
                leadingStrength: horizontalFade.leading,
                trailingStrength: horizontalFade.trailing
            )
            .overlay(alignment: .leading) {
                if let visibleDay, !isLoading {
                    Text(visibleDay, format: .dateTime.weekday(
                        LiveTVLayout.isCompact(width) ? .abbreviated : .wide))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, LiveTVLayout.rowInset)
                        .frame(maxHeight: .infinity)
                        .background(Capsule().fill(palette.cardOpaqueSurface))
                }
            }
            .overlay(alignment: .bottom) {
                if showsNowMarker {
                    LiveTVNowMarker(
                        start: start, now: now, timelineOffset: timelineOffset,
                        viewportSeconds: LiveTVLayout.viewportSeconds(for: width),
                        timelineWidth: LiveTVLayout.timelineWidth(for: width)
                    )
                        .offset(y: LiveTVNowMarker.rulerOffset)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(palette.primaryText)
    }

    private func visibleTicks(tickWidth: CGFloat) -> Range<Int> {
        let count = Int(span / 1_800)
        guard tickWidth > 0, count > 0 else { return 0..<0 }
        let perScreen = Int(ceil(LiveTVLayout.viewportSeconds(for: width) / 1_800))
        let first = Int(max(0, timelineOffset) / tickWidth)
        let lower = min(count, max(0, first - perScreen))
        return lower..<min(count, first + perScreen * 2 + 1)
    }

    private var visibleDay: Date? {
        let seconds = timelineOffset / LiveTVLayout.timelineX(1, for: width)
        let leading = start.addingTimeInterval(seconds.isFinite ? TimeInterval(seconds) : 0)
        return calendar.isDate(leading, inSameDayAs: now) ? nil : leading
    }

    private var horizontalFade: LiveTVScrollFade {
        return LiveTVScrollFade(
            before: timelineOffset,
            after: LiveTVLayout.maximumTimelineOffset(for: width, span: span) - timelineOffset,
            distance: LiveTVLayout.horizontalFade
        )
    }
}

struct LiveTVNowMarker: View {
    #if os(iOS)
    static let size = CGSize(width: 12, height: 7)
    static let rulerOffset: CGFloat = 0
    #else
    static let size = CGSize(width: 20, height: 12)
    static let rulerOffset = LiveTVLayout.gap
    #endif
    let start: Date
    let now: Date
    let timelineOffset: CGFloat
    var viewportSeconds: TimeInterval = 7_200
    let timelineWidth: CGFloat
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let x = timelineWidth * now.timeIntervalSince(start) / viewportSeconds - timelineOffset
            if x >= 0, x <= geometry.size.width {
                Image(systemName: "arrowtriangle.down.fill")
                    .resizable()
                    .foregroundStyle(palette.primaryText)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .shadow(color: .black.opacity(contrast == .increased ? 0.95 : 0.65), radius: 1, y: 1)
                    .transformEffect(CGAffineTransform(translationX: x - Self.size.width / 2, y: 0))
            }
        }
        .frame(height: Self.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveTVElapsedProgramFill: View {
    let elapsedWidth: CGFloat
    @Environment(\.isFocused) private var focused
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    var body: some View {
        #if os(tvOS)
        LiveTVProgramProgressShading(
            elapsedWidth: elapsedWidth, dimsRemaining: focused && focusStyle.usesSystemEffect
        )
        #else
        LiveTVProgramProgressShading(elapsedWidth: elapsedWidth, dimsRemaining: false)
        #endif
    }
}

struct LiveTVProgramProgressShading: View {
    let elapsedWidth: CGFloat
    let dimsRemaining: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geometry in
            let width = min(geometry.size.width, max(0, elapsedWidth))
            if width > 0 {
                Rectangle()
                    .fill(dimsRemaining
                        ? Color.black.opacity(contrast == .increased ? 0.3 : 0.22)
                        : palette.primaryText.opacity(contrast == .increased ? 0.16 : 0.08))
                    .frame(width: dimsRemaining ? geometry.size.width - width : width,
                           height: geometry.size.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: dimsRemaining ? .trailing : .leading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LiveTVLayout.programRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LiveTVGuideRow: View {
    let channel: LiveTVChannel
    var section: LiveTVGuideSection = .channels
    let programs: [LiveTVProgram]
    let start: Date
    let now: Date
    let width: CGFloat
    var span: TimeInterval = LiveTVLayout.timelineSpanSeconds
    let timeline: LiveTVTimelineScroll
    let focus: FocusState<LiveTVBrowseFocus?>.Binding
    let railActive: Bool
    let returnTarget: LiveTVBrowseFocus?
    let favorite: Bool
    let playing: Bool
    let toggleFavorite: () -> Void
    let tune: () -> Void
    let details: (LiveTVProgram) -> Void
    var replay: ((LiveTVProgram) -> Void)? = nil
    let controls: () -> Void
    let top: () -> Void
    let goToNow: () -> Void
    var focusChanged: (LiveTVBrowseFocus, Bool) -> Void = { _, _ in }
    var sources: () -> Void = {}
    var guideTime: () -> Void = {}
    var hide: (() -> Void)?
    var guideGapState: LiveTVGuideGapState?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var focusPolicy: LiveTVGuideRowFocusPolicy?
    var horizontalNavigation: () -> Void = {}
    var selectedTarget: LiveTVBrowseFocus?
    var selectForPreview: (() -> Void)?
    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = LiveTVLayout.rowHeight

    private var rowHeight: CGFloat {
        LiveTVLayout.rowHeight(for: width, scaledHeight: scaledRowHeight)
    }

    private var viewportSeconds: TimeInterval { LiveTVLayout.viewportSeconds(for: width) }

    private var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    private func isFocusDisabled(_ target: LiveTVBrowseFocus) -> Bool {
        #if os(iOS)
        return false
        #else
        if railActive { return returnTarget != target }
        return focusPolicy?.allows(target) == false
        #endif
    }

    var body: some View {
        HStack(spacing: LiveTVLayout.columnGap) {
            LiveTVGuideStation(
                channel: channel, section: section,
                favorite: favorite, playing: playing, tune: tune, toggleFavorite: toggleFavorite,
                controls: controls, top: top, height: rowHeight,
                width: LiveTVLayout.stationWidth(for: width),
                focusChanged: { focusChanged(channelFocus, $0) },
                sources: sources, guideTime: programs.isEmpty ? nil : guideTime, hide: hide,
                selectionAction: selectionAction, selectionMarked: selectionMarked,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem,
                selectForPreview: selectForPreview
            )
                .frame(width: LiveTVLayout.stationWidth(for: width))
                .focused(focus, equals: channelFocus)
                .liveTVFocusGate(isFocusDisabled(channelFocus))
            if programs.isEmpty {
                channelContent(
                    width: timelineWidth,
                    elapsedWidth: timelineWidth * now.timeIntervalSince(start) / viewportSeconds,
                    followsTimeline: true
                )
                    .frame(maxWidth: .infinity)
            } else {
                LiveTVSynchronizedTimeline(
                    timeline: timeline,
                    isFocusedRow: focus.wrappedValue?.rowID == channelFocus.rowID,
                    viewportWidth: timelineWidth,
                    maximumOffset: LiveTVLayout.maximumTimelineOffset(for: width, span: span),
                    horizontalNavigation: horizontalNavigation
                ) {
                    HStack(spacing: 0) {
                        ForEach(timelineItems) { item in
                            if let slot = item.slot {
                                if let program = slot.program {
                                    Button { activate(program) } label: {
                                        LiveTVProgramLabel(
                                            program: program, now: now,
                                            availableWidth: max(0, cellWidth(slot) - LiveTVLayout.rowInset * 2)
                                        )
                                        .padding(.horizontal, min(LiveTVLayout.rowInset, slotWidth(slot) / 4))
                                        .frame(
                                            width: cellWidth(slot),
                                            height: LiveTVLayout.programHeight(in: rowHeight),
                                            alignment: .leading
                                        )
                                        .clipped()
                                        .background {
                                            LiveTVElapsedProgramFill(
                                                elapsedWidth: timelineWidth * now.timeIntervalSince(slot.start) / viewportSeconds
                                            )
                                        }
                                    }
                                    .buttonStyle(LiveTVGuideButtonStyle(
                                        selected: selectedTarget == programFocus(program.id),
                                        surface: .program,
                                        focusChanged: { focusChanged(programFocus(program.id), $0) }
                                    ))
                                    #if os(tvOS)
                                    .frame(width: cellWidth(slot), height: rowHeight)
                                    .clipShape(RoundedRectangle(cornerRadius: LiveTVLayout.programRadius, style: .continuous))
                                    #endif
                                    .padding(.vertical, LiveTVLayout.programInset)
                                    .padding(.trailing, min(LiveTVLayout.cellGap, slotWidth(slot) / 4))
                                    .frame(width: slotWidth(slot), height: rowHeight)
                                    .clipped()
                                    .focused(focus, equals: programFocus(program.id))
                                    .zIndex(focus.wrappedValue == programFocus(program.id) ? 1 : 0)
                                    .liveTVFocusGate(isFocusDisabled(programFocus(program.id)))
                                    .contextMenu {
                                        if let replay, channel.canReplay(program, at: now) {
                                            if program.end <= now {
                                                Button("Replay", systemImage: "play") { replay(program) }
                                            } else {
                                                Button("Watch from Start", systemImage: "backward.end") { replay(program) }
                                            }
                                        }
                                        Button("Program details", systemImage: "info.circle") { details(program) }
                                        LiveTVChannelActions(
                                            favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                                            primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                                            libraryItem: channel.source == .plozz ? program.libraryItem : nil,
                                            openLibraryItem: openLibraryItem)
                                        Button("Search channels", systemImage: "magnifyingglass", action: controls)
                                        Button(action: sources) {
                                            Label {
                                                Text(SettingsCopy.tvSources)
                                            } icon: {
                                                Image(systemName: "antenna.radiowaves.left.and.right")
                                            }
                                        }
                                        Button("Guide time", systemImage: "calendar", action: guideTime)
                                        Button("Back to top", systemImage: "arrow.up.to.line", action: top)
                                        Button("Now", systemImage: "clock", action: goToNow)
                                    }
                                } else {
                                    channelContent(
                                        slotID: slot.id,
                                        width: cellWidth(slot),
                                        elapsedWidth: timelineWidth * now.timeIntervalSince(slot.start) / viewportSeconds
                                    )
                                        .frame(width: cellWidth(slot))
                                        .padding(.trailing, min(LiveTVLayout.cellGap, slotWidth(slot) / 4))
                                        .frame(width: slotWidth(slot), height: rowHeight)
                                        .clipped()
                                }
                            } else {
                                Color.clear.frame(width: item.width, height: rowHeight)
                            }
                        }
                    }
                    .frame(width: LiveTVLayout.timelineContentWidth(for: width, span: span), height: rowHeight)
                }
                .frame(width: timelineWidth, height: rowHeight)
            }
        }
        .frame(height: rowHeight)
    }

    private var channelFocus: LiveTVBrowseFocus {
        .channel(channel.id, section: section)
    }

    private struct TimelineItem: Identifiable {
        let id: String
        let slot: LiveTVGuideSlot?
        let width: CGFloat
    }

    private var timelineItems: [TimelineItem] {
        let slots = LiveTVGuideTimeline.slots(programs: programs, from: start, to: start.addingTimeInterval(span))
        guard timeline.pageWidth > 0 else {
            return slots.map { TimelineItem(id: $0.id, slot: $0, width: slotWidth($0)) }
        }
        let windowStart = start.addingTimeInterval(Double(timeline.page - 1) * viewportSeconds)
        var windowEnd = start.addingTimeInterval(Double(timeline.page + 3) * viewportSeconds)
        #if os(tvOS)
        if timeline.atLeadingEdge, !railActive, focusPolicy?.usesNativeNavigation == false {
            let visibleEnd = start.addingTimeInterval(viewportSeconds)
            windowEnd = slots.first(where: { $0.start >= visibleEnd })?.end ?? visibleEnd
        }
        #endif
        var items: [TimelineItem] = []
        var skipped: CGFloat = 0
        for slot in slots {
            let nearby = slot.end > windowStart && slot.start < windowEnd
            let current = slot.start <= now && now < slot.end
            if nearby || current {
                if skipped > 0 {
                    items.append(TimelineItem(id: "skipped-before-\(slot.id)", slot: nil, width: skipped))
                    skipped = 0
                }
                items.append(TimelineItem(id: slot.id, slot: slot, width: slotWidth(slot)))
            } else {
                skipped += slotWidth(slot)
            }
        }
        if skipped > 0 { items.append(TimelineItem(id: "skipped-end", slot: nil, width: skipped)) }
        return items
    }

    private func programFocus(_ id: String) -> LiveTVBrowseFocus {
        .program(channelID: channel.id, programID: id, section: section)
    }

    private func channelContent(
        slotID: String? = nil, width: CGFloat, elapsedWidth: CGFloat = 0, followsTimeline: Bool = false
    ) -> some View {
        let target = LiveTVBrowseFocus.channelContent(channel.id, slotID: slotID, section: section)
        return Button {
            #if os(iOS)
            focusChanged(target, true)
            if selectionAction != nil { tune() }
            else { selectForPreview?() }
            #else
            tune()
            #endif
        } label: {
            Color.clear.frame(height: rowHeight).overlay(alignment: .leading) {
                LiveTVGuideGap(channelName: channel.name, height: rowHeight)
                    #if os(iOS)
                    .frame(width: width)
                    #endif
                    .background {
                        if followsTimeline {
                            LiveTVTimelineReader(timeline: timeline) {
                                LiveTVElapsedProgramFill(elapsedWidth: elapsedWidth - $0)
                            }
                        } else {
                            LiveTVElapsedProgramFill(elapsedWidth: elapsedWidth)
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LiveTVGuideButtonStyle(
            selected: selectedTarget == target,
            surface: .guide, focusChanged: { focusChanged(target, $0) }
        ))
        #if os(tvOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: LiveTVLayout.rowRadius, style: .continuous))
        #endif
        .focused(focus, equals: target)
        .zIndex(focus.wrappedValue == target ? 1 : 0)
        .liveTVFocusGate(isFocusDisabled(target))
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(guideGapState.flatMap {
            $0 == .loading || $0 == .unrequested || $0 == .failed ? nil : Text($0.title)
        } ?? Text(verbatim: ""))
        .accessibilityHint(Text(selectionAction ?? "Play channel"))
        .accessibilityAddTraits(selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-content-\(section.rawValue)-\(channel.number)-\(slotID ?? "whole")")
        .contextMenu {
            LiveTVChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem)
            Button("Search channels", systemImage: "magnifyingglass", action: controls)
            Button(action: sources) {
                Label {
                    Text(SettingsCopy.tvSources)
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
            }
            Button("Back to top", systemImage: "arrow.up.to.line", action: top)
        }
    }

    private func slotWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
        let seconds = slot.end.timeIntervalSince(slot.start)
        return timelineWidth * seconds / viewportSeconds
    }

    private func cellWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
        slotWidth(slot) - min(LiveTVLayout.cellGap, slotWidth(slot) / 4)
    }

    private var timelineWidth: CGFloat {
        LiveTVLayout.timelineWidth(for: width)
    }

    private func activate(_ program: LiveTVProgram) {
        if program.end <= now, let replay, channel.canReplay(program, at: now) {
            replay(program)
            return
        }
        #if os(iOS)
        if selectionAction == nil {
            focusChanged(programFocus(program.id), true)
            selectForPreview?()
            return
        }
        #endif
        open(program)
    }

    private func open(_ program: LiveTVProgram) {
        if selectionAction != nil || (program.start <= now && now < program.end) { tune() }
        else { details(program) }
    }
}

struct LiveTVGuideStation: View {
    let channel: LiveTVChannel
    let section: LiveTVGuideSection
    let favorite: Bool
    let playing: Bool
    let tune: () -> Void
    let toggleFavorite: () -> Void
    let controls: () -> Void
    let top: () -> Void
    var height: CGFloat? = nil
    var width: CGFloat? = nil
    var focusChanged: ((Bool) -> Void)?
    var sources: () -> Void = {}
    var guideTime: (() -> Void)?
    var hide: (() -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var selectForPreview: (() -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    var body: some View {
        Group {
            if selectionAction != nil {
                Button(action: tune) { stationLabel }
                    .contextMenu {
                        LiveTVChannelActions(
                            favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                            primaryTitle: selectionAction ?? "Play channel", isSelection: true)
                    }
            } else if let selectForPreview {
                Button {
                    focusChanged?(true)
                    selectForPreview()
                } label: {
                    stationLabel
                }
                .contextMenu { channelActions }
            } else {
                Menu {
                    channelActions
                } label: {
                    stationLabel
                }
            }
        }
        .modifier(LiveTVGuideStationStyle(focusChanged: focusChanged))
        #if os(tvOS)
        .menuStyle(.button)
        .frame(width: width ?? LiveTVLayout.stationColumnWidth, height: height ?? LiveTVLayout.rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: LiveTVLayout.rowRadius, style: .continuous))
        #endif
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(Text("Channel \(channel.number)"))
        .accessibilityHint(Text(selectionAction ?? (selectForPreview == nil ? "Channel actions" : "Play channel")))
        .accessibilityAddTraits(playing || selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-\(section.rawValue)-\(channel.number)")
    }

    private var channelActions: some View {
        Group {
            LiveTVChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite, hide: hide,
                libraryItem: libraryItem, openLibraryItem: openLibraryItem
            )
            Divider()
            Button("Search channels", systemImage: "magnifyingglass", action: controls)
            Button(action: sources) {
                Label {
                    Text(SettingsCopy.tvSources)
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
            }
            if let guideTime {
                Button("Guide time", systemImage: "calendar", action: guideTime)
            }
            Button("Back to top", systemImage: "arrow.up.to.line", action: top)
        }
    }

    @ViewBuilder
    private var stationLabel: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            LiveTVNativeGuideLabel(content: stationMark, surface: .station, focusChanged: focusChanged)
        } else {
            stationMark
        }
        #else
        stationMark
        #endif
    }

    private var stationMark: some View {
        LiveTVStationMark(
            channel: channel,
            plateSize: CGSize(
                width: width ?? LiveTVLayout.stationColumnWidth, height: height ?? LiveTVLayout.rowHeight
            ),
            cornerRadius: LiveTVLayout.rowRadius,
            contentInset: LiveTVLayout.guideStationArtworkInset,
            horizontalContentInset: LiveTVLayout.guideStationHorizontalArtworkInset,
            usesControlBackground: usesNativeStationBackground
        )
        .clipped()
        .overlay(alignment: .topTrailing) {
            if selectionMarked {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.8))
                    .padding(10)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var usesNativeStationBackground: Bool {
        #if os(tvOS)
        focusStyle.usesSystemEffect
        #else
        false
        #endif
    }
}

private struct LiveTVChannelActions: View {
    let favorite: Bool
    let play: () -> Void
    let toggleFavorite: () -> Void
    let hide: (() -> Void)?
    var primaryTitle: LocalizedStringResource = "Play channel"
    var isSelection = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?

    var body: some View {
        Button(action: play) {
            Label {
                Text(primaryTitle)
            } icon: {
                Image(systemName: isSelection ? "rectangle.split.2x2" : "play.fill")
            }
        }
        Button(
            favorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: favorite ? "star.slash" : "star", action: toggleFavorite
        )
        if !isSelection, let libraryItem, let openLibraryItem {
            LibraryChannelNavigationButton(item: libraryItem, action: openLibraryItem)
        }
        if let hide {
            Button("Hide channel", systemImage: "eye.slash", action: hide)
        }
    }
}

struct LiveTVProgramLabel: View {
    let program: LiveTVProgram
    let now: Date
    var availableWidth: CGFloat? = nil
    @ScaledMetric(relativeTo: .subheadline) private var minimumTitleWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
            if let availableWidth, availableWidth < minimumTitleWidth {
                Image(systemName: "ellipsis").font(.caption)
            } else {
                Text(program.title).font(PlozzTypography.font(size: fontSize, weight: .regular))
                    .lineLimit(availableWidth == nil ? 2 : 1)
            }
            if availableWidth == nil {
                Text(program.start, format: .dateTime.hour().minute())
                    .font(.caption.monospacedDigit()).opacity(0.7)
                    .lineLimit(1)
            }
            if availableWidth == nil, program.start <= now && now < program.end {
                ProgressView(value: program.progress(at: now)).tint(ThemePalette.brandBlue)
                    .accessibilityLabel("Program progress")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(program.title))
        .accessibilityValue(
            Text("\(program.start, format: .dateTime.hour().minute()) to \(program.end, format: .dateTime.hour().minute())")
        )
    }
}

struct LiveTVGuideGap: View {
    let channelName: String
    let height: CGFloat
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize
    var body: some View {
        Text(channelName)
            .font(PlozzTypography.font(size: fontSize, weight: .regular))
            #if os(tvOS)
            .foregroundStyle(.primary)
            #else
            .foregroundStyle(palette.primaryText.opacity(0.8))
            #endif
            .lineLimit(2)
            .padding(.horizontal, LiveTVLayout.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .accessibilityHint("No program listing for this time.")
    }
}

@MainActor
@Observable
final class LiveTVTimelineScroll {
    var offset: CGFloat { didSet { updatePage() } }
    private(set) var page = 0
    private(set) var atLeadingEdge = true
    @ObservationIgnored var pageWidth: CGFloat = 0 { didSet { updatePage() } }
    @ObservationIgnored var pageSeconds: TimeInterval = 0 { didSet { updatePage() } }
    private(set) var block = 0
    @ObservationIgnored var settled: ((CGFloat) -> Void)?
    @ObservationIgnored var moved: ((CGFloat) -> Void)?
    @ObservationIgnored private var commit: Task<Void, Never>?

    init(offset: CGFloat = 0) {
        self.offset = offset
        self.atLeadingEdge = offset <= 0
    }

    private func updatePage() {
        let leading = offset <= 0
        if atLeadingEdge != leading { atLeadingEdge = leading }
        let next = pageWidth > 0 ? Int(max(0, offset) / pageWidth) : 0
        if next != page { page = next }
        let seconds = pageWidth > 0 ? Double(max(0, offset) / pageWidth) * pageSeconds : 0
        let nextBlock = Int(seconds / LiveTVLayout.timelineSpanSeconds)
        if nextBlock != block { block = nextBlock }
    }

    func scrolled(to value: CGFloat) {
        offset = value
        moved?(value)
        commit?.cancel()
        commit = Task { [weak self] in
            try? await LiveTVTimer.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.settled?(self.offset)
        }
    }

    func stop() {
        commit?.cancel()
        commit = nil
        settled = nil
        moved = nil
    }
}

struct LiveTVTimelineReader<Content: View>: View {
    let timeline: LiveTVTimelineScroll
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(timeline.offset) }
}

private struct LiveTVSynchronizedTimeline<Content: View>: View {
    let timeline: LiveTVTimelineScroll
    let isFocusedRow: Bool
    let viewportWidth: CGFloat
    let maximumOffset: CGFloat
    let horizontalNavigation: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var position = ScrollPosition(x: 0)
    @State private var tracking = Tracking()
    @State private var isDragging = false

    private final class Tracking {
        var current: CGFloat = 0
        var synchronizationTarget: CGFloat?
    }

    var body: some View {
        ScrollView(.horizontal) {
            content()
        }
        .scrollIndicators(.hidden)
        .modifier(LiveTVTimelineEdgeFade(timeline: timeline, maximumOffset: maximumOffset))
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            isDragging = phase == .tracking || phase == .interacting || phase == .decelerating
            if isDragging { tracking.synchronizationTarget = nil }
        }
        .onScrollGeometryChange(for: CGFloat.self) {
            min(max(0, $0.contentOffset.x + $0.contentInsets.leading), maximumOffset)
        } action: { _, value in
            tracking.current = value
            if let target = tracking.synchronizationTarget {
                if abs(target - value) < 1 { tracking.synchronizationTarget = nil }
                return
            }
            guard isFocusedRow || isDragging, abs(timeline.offset - value) >= 1 else { return }
            if isDragging { horizontalNavigation() }
            timeline.scrolled(to: value)
        }
        .modifier(LiveTVTimelineFollower(
            timeline: timeline, viewportWidth: viewportWidth, maximumOffset: maximumOffset,
            synchronize: synchronize
        ))
        .onAppear { synchronize(to: timeline.offset) }
    }

    private func synchronize(to value: CGFloat) {
        guard abs(tracking.current - value) >= 1 else { return }
        tracking.synchronizationTarget = value
        position.scrollTo(x: value)
    }
}

private struct LiveTVTimelineFollower: ViewModifier {
    let timeline: LiveTVTimelineScroll
    let viewportWidth: CGFloat
    let maximumOffset: CGFloat
    let synchronize: (CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: timeline.offset) { _, value in synchronize(value) }
            .onChange(of: viewportWidth) { _, _ in
                synchronize(min(timeline.offset, maximumOffset))
            }
    }
}

private struct LiveTVTimelineEdgeFade: ViewModifier {
    let timeline: LiveTVTimelineScroll
    let maximumOffset: CGFloat

    func body(content: Content) -> some View {
        let fade = LiveTVScrollFade(
            before: timeline.offset, after: maximumOffset - timeline.offset,
            distance: LiveTVLayout.horizontalFade
        )
        content.horizontalEdgeFadeMask(
            fadeWidth: LiveTVLayout.horizontalFade,
            leadingStrength: fade.leading,
            trailingStrength: fade.trailing
        )
    }
}
#endif
