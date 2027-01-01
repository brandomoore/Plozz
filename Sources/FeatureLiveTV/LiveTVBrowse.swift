#if os(tvOS)
import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

typealias LiveTVBrowseFocus = LiveTVGuideFocusTarget

enum PrototypeGuidePlateRequest: Equatable {
    case lastFocusedItem
    case firstVisibleRow
}

#if DEBUG
@MainActor enum GuideNavigationProfileHook {
    static var focus: ((LiveTVGuideFocusTarget) -> Void)?
    static var verticalRoute: ((String) -> Void)?
}
#endif

struct PrototypeMountedRows: Equatable {
    private var counts: [LiveTVGuideRowID: Int] = [:]

    func contains(_ row: LiveTVGuideRowID) -> Bool { counts[row] != nil }

    mutating func insert(_ row: LiveTVGuideRowID) { counts[row, default: 0] += 1 }

    mutating func remove(_ row: LiveTVGuideRowID) {
        guard let count = counts[row] else { return }
        counts[row] = count > 1 ? count - 1 : nil
    }
}

struct LiveTVBrowser: View {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    var lineupNotice: LocalizedStringResource?
    let selection: LiveTVGuideHeroSelection
    @Binding var railActive: Bool
    @Binding var hasFocus: Bool
    let topRequest: Int
    var topRequestMovesFocus = true
    let nowRequest: Int
    @Binding var guideOffset: TimeInterval
    @Binding var timeAnchor: Date
    @Binding var timelineOffset: CGFloat
    let restoreFocusRequest: Int
    let isPresented: Bool
    var isBehindPlayer = false
    let isRestoringFocus: Bool
    let restoresPlaybackFocus: Bool
    var guideFocusMayScroll = true
    let watchOrigin: LiveTVGuideRowID?
    let focusRestored: (Int) -> Void
    let tune: (LiveTVGuideRowID) -> Void
    var replay: ((LiveTVProgram) -> Void)?
    let details: (LiveTVProgram) -> Void
    let openControls: () -> Void
    let openSources: () -> Void
    let openGuideTime: () -> Void
    let openToolbar: (() -> Void)?
    let isLoading: Bool
    let loadFailed: Bool
    let reload: () -> Void
    var openChannelManagement: (() -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectedChannelIDs: Set<String> = []
    var libraryCatalog: LiveTVLibraryCatalogRevision?
    var loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var leadingExit: (() -> Void)?
    var topExit: (() -> Void)?
    var plateRequest: Binding<PrototypeGuidePlateRequest?>?
    var isEmbeddedInPlayer = false
    var previewChannel: ((LiveTVGuideRowID) -> Void)?
    var onChannelSelect: ((LiveTVChannel) -> Void)?
    var onProgramRemind: ((LiveTVChannel, LiveTVProgram) -> Void)?
    @State private var viewport = PrototypeGuideViewport()
    @State private var pendingFocus: LiveTVBrowseFocus?
    @State private var restorationFallback: LiveTVBrowseFocus?
    @State private var verticalFade = LiveTVScrollFade()
    @State private var focusMemory = PrototypeBrowseFocusMemory()
    @State private var focusEpoch = 0
    @State private var mountedRows = PrototypeMountedRows()
    @State private var restrictDirectionalEntry = true
    @State private var guideHours = Self.initialGuideHours
    @State private var guideWidth: CGFloat = 0
    @State private var timeline = LiveTVTimelineScroll()
    @State private var appliedPreparationRevision = 0
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    @State private var nativeScroll = LiveTVGuideScrollController()
    @State private var browsesTimeline = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var timelineJump: PrototypeGuideTimelineJump?
    @Environment(\.prototypeGuideSheetPlan) private var sheetPlan
    @ScaledMetric(relativeTo: .subheadline) private var nativeRowHeight = LiveTVLayout.rowHeight
    @Environment(\.displayScale) private var displayScale
    @FocusState private var nativeListFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var scaledGlassFontSize = LiveTVLayout.guideFontSize
    @Environment(\.liveTVGuideDensity) private var guideDensity
    private var glassFontSize: CGFloat { guideDensity.cellFontSize(scaledGlassFontSize) }
    @Environment(\.themePalette) private var palette
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @Environment(\.calendar) private var calendar
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.prototypeGuideAnimationsPaused) private var animationsPaused
    @Environment(\.liveTVGuideStationMarks) private var stationMarks
    @Environment(\.renameGuideChannel) private var renameChannel
    @Environment(\.changeChannelLogo) private var changeLogo

    private func rowPitch(width: CGFloat) -> CGFloat {
        sheetPlan?.rowPitch ?? LiveTVLayout.pixelAligned(guideRowHeight(width: width), scale: displayScale) + LiveTVLayout.rowGap
    }

    private var roomChanged: ((CGFloat) -> Void)? {
        return nil
    }

    private func guideRowHeight(width: CGFloat) -> CGFloat {
        let scaled = LiveTVLayout.rowHeight(for: width, scaledHeight: nativeRowHeight)
        return scaled
    }
    @FocusState private var focused: LiveTVBrowseFocus?
    @FocusState private var recoveryFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var lastFocused: LiveTVBrowseFocus? {
        get { focusMemory.lastFocused }
        nonmutating set { focusMemory.lastFocused = newValue; focusEpoch &+= 1 }
    }

    private var confirmedFocus: LiveTVBrowseFocus? {
        get { focusMemory.confirmedFocus }
        nonmutating set { focusMemory.confirmedFocus = newValue; focusEpoch &+= 1 }
    }

    private var selectedID: String? {
        get { focusMemory.confirmedFocus == nil ? selection.channelID : selection.untracked.channelID }
        nonmutating set { selection.setChannel(newValue) }
    }

    private var selectedRowID: LiveTVGuideRowID? {
        get { focusMemory.confirmedFocus == nil ? selection.rowID : selection.untracked.rowID }
        nonmutating set { selection.setRow(newValue) }
    }

    private var focusedProgram: LiveTVProgram? {
        get { selection.untracked.program }
        nonmutating set { selection.setProgram(newValue) }
    }

    private func loadRequests(_ phase: PrototypeGuideLoads.Phase, preparationRevision: Int) -> (LiveTVGuideRowID?) -> PrototypeGuideLoads.Requests {
        { top in
            let active = phase != .idle
            let anchor = phase == .behindPlayer ? restorationTarget?.rowID ?? top : top
            let above = phase == .behindPlayer
                ? LiveTVServerGuideRequest.rowsOnScreen : LiveTVServerGuideRequest.defaultRowsAbove
            let window = guideOpenTraced("browse.serverGuideRequest") {
                serverGuideRequest(top: anchor, rowsAbove: above, active: active)
                    .map { LiveTVServerGuideWork.Request(window: $0, preparationRevision: preparationRevision) }
            }
            let savedWindow = window ?? guideOpenTraced("browse.savedServerGuideRequest") {
                savedServerGuideRequest(top: anchor, rowsAbove: above, active: active)
                    .map { LiveTVServerGuideWork.Request(window: $0, preparationRevision: preparationRevision) }
            }
            return .init(
                saved: savedWindow,
                server: phase == .visible ? window : nil,
                cached: cachedGuideRequest(top: anchor, rowsAbove: above, active: active),
                library: libraryGuideRequest(top: anchor, rowsAbove: above, active: active))
        }
    }

    var body: some View {
        let _ = focusEpoch
        GeometryReader { geometry in
            let focusReturnTarget = returnTarget
            VStack(spacing: LiveTVLayout.rulerGap) {
                if !guideOpenTraced("browse.guideChannels", { model.guideChannels.isEmpty }) || isLoading {
                    if geometry.size.width > 0 {
                        PrototypeGuideRuler(
                            timeline: timeline, start: guideStart, now: model.now, width: geometry.size.width,
                            tickAnchor: timelineOffset, span: guideSpan, isLoading: isLoading)
                        .liveTVFocusGate(railActive || isRestoringFocus)
                    } else {
                        LiveTVGuideSectionLabel(section: currentSection)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if isLoading {
                    LiveTVGuideSkeletonRows(width: geometry.size.width)
                        .overlay { PrototypeGuideLoadingStatus(preparation: guidePreparation?.notificationStatus) }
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
                        Text("Your channels are still saved. Show Hidden Channels to bring them back.")
                    } actions: {
                        if let openChannelManagement {
                            Button("Show Hidden Channels", action: openChannelManagement)
                                .buttonStyle(LiveTVButtonStyle())
                                .focused($recoveryFocused)
                        }
                    }
                } else if model.guideChannels.isEmpty, model.searchGuide?.isComplete ?? true {
                    ContentUnavailableView {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Label("Loading guide listings", systemImage: "calendar")
                        } else {
                            Label("No matching channels", systemImage: "line.3.horizontal.decrease.circle")
                        }
                    } description: {
                        if model.guideOnly && imports.guidePhase == .loading {
                            Text("Matching channels appear as each guide source loads. Clear filters to browse all channels now.")
                        } else if let lineupNotice {
                            Text(lineupNotice)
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
                    let directional = !gatesFocus && !voiceOver
                    let plateDirectional = directional && plateRequest != nil
                    LiveTVNativeGuideList(
                        rows: guideOpenTraced("browse.guideRowIDs") { model.guideRowIDs },
                        rowHeight: rowPitch(width: geometry.size.width),
                        sectionHeight: 0,
                        scrollController: nativeScroll,
                        scrolled: { row, offset in
                            if scrollID != row { scrollID = row }
                            let fade = LiveTVScrollFade(before: offset)
                            if verticalFade != fade { verticalFade = fade }
                        },
                        viewportChanged: isEmbeddedInPlayer ? nil : { row, relativeOffset in
                            imports.noteGuideViewport(anchor: row, relativeOffset: Double(relativeOffset))
                        },
                        initialViewport: isEmbeddedInPlayer ? nil : imports.restoredGuideViewport.map {
                            PrototypeGuideListViewport(row: $0.anchor, relativeOffset: CGFloat($0.relativeOffset))
                        },
                        revision: { nativeRowRevision($0, width: geometry.size.width, gatesFocus: gatesFocus,
                                                       returnTarget: focusReturnTarget) },
                        leadingExit: directional ? leadingExit : nil,
                        topExit: directional ? topExit : nil,
                        focusNow: plateDirectional ? focusNowOnRow : nil,
                        nowTimelineX: plateDirectional ? nowTimelineX : nil,
                        isAtNowBoundary: plateDirectional ? isAtNowBoundary : nil,
                        focusChannel: focusChannelPlate,
                        focusEarlierSlot: plateDirectional ? focusEarlierSlot : nil,
                        didBrowseHorizontally: { if !browsesTimeline { browsesTimeline = true } },
                        focusAdjacentCurrent: !browsesTimeline && directional ? focusCurrentRow : nil,
                        focusAcceleratedRow: directional ? focusCurrentRow : nil,
                        hasProgrammePlane: { row in
                            !model.programs(for: row.channelID, from: guideStart, hours: guideHours).isEmpty
                        },
                        timelineWidth: LiveTVLayout.timelineContentWidth(for: geometry.size.width, span: guideSpan),
                        pinnedWidth: LiveTVLayout.stationWidth(for: geometry.size.width) + LiveTVLayout.columnGap,
                        initialTimelineOffset: timelineOffset,
                        timelineJump: timelineJump,
                        timelineDidScroll: { timeline.scrolled(to: $0, animated: $1) },
                        glassRow: { row in
                            glassRowInput(row, width: geometry.size.width, gatesFocus: gatesFocus,
                                          returnTarget: focusReturnTarget)
                        },
                        glassInputs: glassInputs(width: geometry.size.width, gatesFocus: gatesFocus,
                                                 returnTarget: focusReturnTarget),
                        glassFocusChanged: confirmFocus,
                        requestListFocus: { nativeListFocused = true },
                        motionChanged: { imports.guideMotion.setMoving($0, source: "list") }
                    ) { row in
                        if let entry = model.guideEntry(for: row) {
                            let content = guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget,
                                                   scrollTo: nativeScroll.scrollTo)
                            rowPlane(entry) { content.inPlane(.stationary) }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    } scrollingContent: { row in
                        if let entry = model.guideEntry(for: row) {
                            let content = guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget,
                                                   scrollTo: nativeScroll.scrollTo)
                            content.inPlane(.programmes)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                    .focused($nativeListFocused)
                    .frame(height: sheetPlan?.listHeight)
                    .modifier(PrototypeWholeGuideRows(
                        isActive: sheetPlan == nil,
                        pitch: rowPitch(width: geometry.size.width),
                        gap: LiveTVLayout.rowGap,
                        maxRows: Self.maxVisibleRows(count: model.guideRowIDs.count),
                        roomChanged: roomChanged))
                    .onChange(of: topRequest) { _, _ in
                        goToTop(scrollTo: nativeScroll.scrollTo, movesFocus: !railActive && topRequestMovesFocus)
                    }
                    .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                        await restoreFocus(
                            scrollTo: nativeScroll.scrollTo, isVisible: nativeScroll.isVisible,
                            width: geometry.size.width)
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
                Self.extendGuideIfNeeded(at: adjustedOffset, width: new, hours: $guideHours, pages: 2)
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
            timeline.settled = {
                committed.wrappedValue = $0
                Self.extendGuideIfNeeded(at: $0, width: width.wrappedValue, hours: hours, pages: 2)
            }
            timeline.moved = { Self.extendGuideIfNeeded(at: $0, width: width.wrappedValue, hours: hours, pages: 0.5) }
        }
        .onDisappear {
            timeline.stop()
        }
        .onChange(of: guideStart) { _, _ in
            guideHours = LiveTVLayout.hoursCoveringTimelineOffset(timelineOffset, for: guideWidth)
            Self.extendGuideIfNeeded(at: timelineOffset, width: guideWidth, hours: $guideHours, pages: 2)
            refocusIfProgramLeftWindow()
        }
        .onChange(of: model.guideWindowStart) { old, new in
            shiftScrolledTimeline(from: old, to: new)
        }
        .onChange(of: timelineOffset, initial: true) { _, value in
            if abs(timeline.offset - value) >= 1 {
                guideHours = max(guideHours, LiveTVLayout.hoursCoveringTimelineOffset(value, for: guideWidth))
                setTimelineOffset(value)
            }
        }
        .background { LiveTVGuideSurface() }
        .focusSection()
        .onChange(of: plateRequest?.wrappedValue) { _, request in
            guard let request else { return }
            plateRequest?.wrappedValue = nil
            guard isPresented, !isRestoringFocus, !railActive, !voiceOver else { return }
            let firstVisible = nativeScroll.firstVisibleRow?()
            switch request {
            case .lastFocusedItem:
                let rememberedRow = lastFocused?.rowID
                switch LiveTVMenuRowReturn.resolve(
                    last: lastFocused,
                    isAvailable: lastFocused?.isAvailable(in: model, from: guideStart, hours: guideHours) == true,
                    isRowVisible: rememberedRow.map(nativeScroll.isVisible) == true,
                    rowOnNow: rememberedRow.flatMap { row in
                        model.guideEntry(for: row).map { _ in
                            LiveTVBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
                        }
                    },
                    firstVisibleRow: firstVisible
                ) {
                case let .item(target): requestRowFocus(target)
                case let .plate(row): focusChannelPlate(row)
                case nil: break
                }
            case .firstVisibleRow:
                if let firstVisible { focusChannelPlate(firstVisible) }
            }
        }
        .onExitCommand(perform: openToolbar.map { action in
            { if !isRestoringFocus, !TVBackConsumption.wasJustConsumed() { action() } }
        })
        .onAppear { applyConfirmedFocus(confirmedFocus) }
        .onChange(of: nowRequest) { _, _ in goToNow() }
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
                let section = selectedRowID?.section
                let replacement = selectedID.flatMap { model.guideRow(for: $0, preferring: section) } ?? rows.first?.id
                let wasOnPlate = if case .channel = lastFocused { true } else { false }
                selectedRowID = replacement
                selectedID = replacement?.channelID
                scrollID = replacement
                lastFocused = replacement.map {
                    wasOnPlate ? .channel($0.channelID, section: $0.section)
                        : .defaultContent(in: model, row: $0, from: guideStart, hours: guideHours)
                }
                if hasFocus, !isRestoringFocus {
                    pendingFocus = lastFocused
                    setFocus(lastFocused)
                }
            }
            if let currentViewport = viewport.untracked, model.guideEntry(for: currentViewport) == nil {
                scrollID = selectedRowID ?? rows.first?.id
            }
        }
        .onChange(of: browseReturnTarget) { _, target in
            guard requiresContentFocusHandoff, let target else { return }
            pendingFocus = target
            setFocus(target)
        }
        .background {
            PrototypeGuideLoads(
                viewport: viewport,
                guideChannelsRevision: model.guideChannelsRevision,
                serverReferencesRevision: imports.serverChannelReferencesRevision,
                isPresentingRetainedRows: imports.isPresentingRetainedRows,
                serverGuideSourceIDs: serverGuideSourceIDs.union(imports.provisionalServerGuideSourceIDs),
                requests: loadRequests(
                    .init(isPresented: isPresented, isBehindPlayer: isBehindPlayer, isSceneActive: scenePhase == .active),
                    preparationRevision: guidePreparation?.completionRevision ?? 0),
                loadSaved: loadSavedServerGuides, loadServer: loadServerGuides, loadRest: loadRemainingServerGuides,
                loadCached: loadCachedWindow, loadLibrary: loadLibraryWindow)
        }
        .onDisappear { hasFocus = false }
    }

    private func loadSavedServerGuides(_ guideRequest: LiveTVServerGuideRequest?) async {
        guard let guideRequest else { return }
        let channelIDs = guideRequest.channels.map(\.id)
        var preloadStart = guideRequest.from
        while preloadStart < guideRequest.to, !Task.isCancelled {
            let preloadEnd = min(guideRequest.to, preloadStart.addingTimeInterval(Self.guideStepSeconds))
            await imports.preloadCachedServerGuides(
                channelIDs: channelIDs,
                from: preloadStart, to: preloadEnd, into: model
            )
            preloadStart = preloadEnd
        }
    }

    private func loadServerGuides(
        _ work: LiveTVServerGuideWork.Request, begin: () -> Bool, isLatest: () -> Bool
    ) async -> Bool {
        let guideRequest = work.window
        let channelIDs = guideRequest.channels.map(\.id)
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return false }
        await imports.guideMotion.waitUntilStill()
        guard !Task.isCancelled, begin() else { return false }
        var blockStart = guideRequest.from
        let force = appliedPreparationRevision != work.preparationRevision
        while blockStart < guideRequest.to, !Task.isCancelled {
            let blockEnd = min(guideRequest.to, blockStart.addingTimeInterval(Self.guideStepSeconds))
            await imports.reloadServerGuides(
                channelIDs: channelIDs,
                from: blockStart, to: blockEnd, into: model, force: force
            )
            blockStart = blockEnd
            if !isLatest() { break }
        }
        guard !Task.isCancelled, blockStart >= guideRequest.to else { return false }
        appliedPreparationRevision = work.preparationRevision
        return true
    }

    private func loadRemainingServerGuides(_ guideRequest: LiveTVServerGuideRequest?) async {
        guard let guideRequest else { return }
        let channelIDs = guideRequest.channels.map(\.id)
        let rest = LiveTVServerGuideRequest.remainingChannelIDs(
            rows: model.guideRowIDs, requested: channelIDs,
            references: imports.serverChannelReferences, enabledSourceIDs: serverGuideSourceIDs,
            feeds: model.listingChannelIDs)
        for offset in stride(from: 0, to: rest.count, by: LiveTVServerGuideRequest.prefetchBatchSize) {
            let batch = Array(rest[offset..<min(rest.count, offset + LiveTVServerGuideRequest.prefetchBatchSize)])
            var start = guideRequest.from
            while start < guideRequest.to {
                await imports.guideMotion.waitUntilStill()
                guard !Task.isCancelled else { return }
                let end = min(guideRequest.to, start.addingTimeInterval(Self.guideStepSeconds))
                await imports.reloadServerGuides(channelIDs: batch, from: start, to: end, into: model)
                start = end
            }
        }
    }

    private func loadCachedWindow(_ cachedWindowRequest: LiveTVGuideWindowRequest?) async {
        guard let cachedWindowRequest else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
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

    private func loadLibraryWindow(_ generatedWindowRequest: LiveTVLibraryGuideRequest?) async {
        guard let generatedWindowRequest else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
        } catch is CancellationError {
            return
        } catch {
            assertionFailure("Unexpected library guide delay failure")
            return
        }
        guard !Task.isCancelled else { return }
        loadLibraryGuide?(generatedWindowRequest.channelIDs, generatedWindowRequest.range)
    }

    private static var showsSectionLabels: Bool {
        false
    }

    private struct PrototypeGuideRowRevision: Equatable {
        let entry: LiveTVGuideChannel
        let showsSection: Bool
        let programs: [LiveTVProgram]
        let start: Date
        let hours: Int
        let now: Date
        let width: CGFloat
        let gatesFocus: Bool
        let returnTarget: LiveTVBrowseFocus?
        let favorite: Bool
        let playing: Bool
        let gapState: LiveTVGuideGapState
        let selectionAction: LocalizedStringResource?
        let selectionMarked: Bool
        let routesGlassPresentation: Bool
        let reminders: Set<String>
        let searchMatches: Set<String>
        let page: Int
    }

    private func focusCurrentRow(_ row: LiveTVGuideRowID) {
        requestRowFocus(.defaultContent(in: model, row: row, from: guideStart, hours: guideHours),
                        usesNativeCell: true)
    }

    private func focusNowOnRow(_ row: LiveTVGuideRowID) {
        guard model.now >= guideStart, model.now < guideStart.addingTimeInterval(guideSpan) else {
            goToNow()
            return
        }
        revealCurrentTime(width: guideWidth)
        browsesTimeline = false
        requestRowFocus(horizontalNowTarget(on: row))
    }

    private func nowTimelineX() -> CGFloat? {
        guard !browsesTimeline, model.now >= guideStart, model.now < guideStart.addingTimeInterval(guideSpan) else {
            return nil
        }
        return LiveTVLayout.timelineX(model.now.timeIntervalSince(guideStart), for: guideWidth)
    }

    private func isAtNowBoundary(_ row: LiveTVGuideRowID, offset: CGFloat, focus: LiveTVBrowseFocus?) -> Bool {
        let nowX = LiveTVLayout.timelineX(model.now.timeIntervalSince(guideStart), for: guideWidth)
        return model.now >= guideStart && model.now < guideStart.addingTimeInterval(guideSpan)
            && offset <= nowX + 1 && (focus ?? confirmedFocus) == horizontalNowTarget(on: row)
    }

    private func focusChannelPlate(_ row: LiveTVGuideRowID) {
        browsesTimeline = false
        requestRowFocus(.channel(row.channelID, section: row.section))
    }

    private func horizontalSlots(on row: LiveTVGuideRowID) -> [LiveTVGuideSlot] {
        let programs = model.programs(for: row.channelID, from: guideStart, hours: guideHours)
        guard !programs.isEmpty else { return [] }
        return LiveTVGuideRow.drawnSlots(programs: programs, start: guideStart, span: guideSpan, width: guideWidth)
    }

    private func horizontalTarget(for slot: LiveTVGuideSlot, on row: LiveTVGuideRowID) -> LiveTVBrowseFocus {
        if let program = slot.program {
            return .program(channelID: row.channelID, programID: program.id, section: row.section)
        }
        return .channelContent(row.channelID, slotID: slot.id, section: row.section)
    }

    private func horizontalNowTarget(on row: LiveTVGuideRowID) -> LiveTVBrowseFocus {
        if let slot = horizontalSlots(on: row).first(where: { $0.start <= model.now && model.now < $0.end }) {
            return horizontalTarget(for: slot, on: row)
        }
        return .channelContent(row.channelID, section: row.section)
    }

    private func focusEarlierSlot(
        _ row: LiveTVGuideRowID, offset: CGFloat, viewport: CGFloat, focus: LiveTVBrowseFocus?
    ) -> Bool {
        let current = focus ?? confirmedFocus
        let slots = horizontalSlots(on: row)
        guard let index = slots.firstIndex(where: { horizontalTarget(for: $0, on: row) == current }),
              index > slots.startIndex else { return false }
        let previous = slots[index - 1]
        let start = LiveTVLayout.timelineX(previous.start.timeIntervalSince(guideStart), for: guideWidth)
        let end = LiveTVLayout.timelineX(previous.end.timeIntervalSince(guideStart), for: guideWidth)
        let reveal = max(0, min(offset, max(start, end - viewport)))
        guard offset - reveal <= viewport else { return false }
        if reveal < offset {
            setTimelineOffset(reveal, animated: !reduceMotion)
            nativeScroll.jump(toTimelineOffset: reveal, animated: !reduceMotion)
        }
        requestRowFocus(horizontalTarget(for: previous, on: row))
        return true
    }

    private func requestRowFocus(_ target: LiveTVBrowseFocus, usesNativeCell: Bool = false) {
        let row = target.rowID
        pendingFocus = target
        if !isRestoringFocus {
            #if DEBUG
            GuideNavigationProfileHook.verticalRoute?("submit row=\(row.channelID) glass=true")
            #endif
            nativeScroll.focus(target)
            pendingFocus = nil
            return
        }
        let ready = usesNativeCell ? nativeScroll.hasVisibleCell(row) : mountedRows.contains(row)
        #if DEBUG
        GuideNavigationProfileHook.verticalRoute?("request row=\(row.channelID) nativeReady=\(ready) mounted=\(mountedRows.contains(row)) visible=\(nativeScroll.isVisible(row)) restoring=\(isRestoringFocus)")
        #endif
        if ready {
            completePendingFocus(row)
        } else {
            nativeScroll.scrollTo(row, anchor: .center)
            if usesNativeCell, pendingFocus == target, nativeScroll.hasVisibleCell(row, layingOut: true) {
                completePendingFocus(row)
            }
        }
    }

    private func rowPlane<Content: View>(
        _ entry: LiveTVGuideChannel, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.sectionLabelGap) {
            content()
        }
        .id(entry.id)
        .onAppear { mountRow(entry.id) }
        .onDisappear { mountedRows.remove(entry.id) }
    }

    private func mountRow(_ row: LiveTVGuideRowID) {
        mountedRows.insert(row)
        completePendingFocus(row)
    }

    private func guideRow(
        _ entry: LiveTVGuideChannel, width: CGFloat, returnTarget: LiveTVBrowseFocus?,
        scrollTo: @escaping (LiveTVGuideRowID, UnitPoint) -> Void
    ) -> LiveTVGuideRow {
        let channel = entry.channel
        return LiveTVGuideRow(
            channel: channel, section: entry.section,
            programs: model.programs(for: channel.id, from: guideStart, hours: guideHours),
            start: guideStart, now: model.now,
            width: width, span: guideSpan, timeline: timeline, focus: $focused,
            railActive: (railActive && restrictDirectionalEntry)
                || isRestoringFocus || requiresContentFocusHandoff,
            returnTarget: returnTarget,
            favorite: model.favoriteIDs.contains(channel.id),
            playing: model.playingChannelID == channel.id,
            toggleFavorite: { model.toggleFavoriteWithFeedback(channel.id) },
            tune: { tune(entry.id) }, details: details, controls: openControls,
            top: { goToTop(scrollTo: scrollTo) }, goToNow: goToNow,
            focusChanged: confirmFocus, sources: openSources, guideTime: openGuideTime,
            guideGapState: imports.gapState(for: channel, from: dataRange.start, to: dataRange.end),
            selectionAction: selectionAction.map {
                selectedChannelIDs.contains(channel.id) ? "Show in Multiview" : $0
            },
            selectionMarked: selectedChannelIDs.contains(channel.id),
            openLibraryItem: openLibraryItem,
            selectedTarget: touchSelection,
            selectForPreview: previewChannel.map { action in { action(entry.id) } },
            onChannelSelect: onChannelSelect.map { action in { action(channel) } },
            onProgramRemind: onProgramRemind.map { action in { program in action(channel, program) } },
            reminderProgramIDs: onProgramRemind == nil ? [] : model.reminders.programIDs(on: channel.id),
            searchMatchIDs: model.searchGuideProgramIDs(on: channel.id)
        )
    }

    private var serverGuideSourceIDs: Set<String> {
        Set(imports.serverSourceSummaries.filter {
            $0.value.isEnabled && $0.value.availability?.supportsGuide == true
                && $0.value.guideFailure != .permissionDenied
        }.map(\.key))
    }

    private func savedServerGuideRequest(top: LiveTVGuideRowID?, rowsAbove: Int, active: Bool) -> LiveTVServerGuideRequest? {
        guard active else { return nil }
        let guideSources = serverGuideSourceIDs.union(imports.provisionalServerGuideSourceIDs)
        guard !guideSources.isEmpty else { return nil }
        return LiveTVServerGuideRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            references: imports.serverChannelReferences, enabledSourceIDs: guideSources,
            from: dataRange.start, to: dataRange.end,
            catalogRefreshes: Dictionary(uniqueKeysWithValues: imports.serverSources.compactMap { source in
                source.lastRefresh.map { (source.id, $0) }
            }),
            rowsAbove: rowsAbove, feeds: model.listingChannelIDs
        )
    }

    private func serverGuideRequest(top: LiveTVGuideRowID?, rowsAbove: Int, active: Bool) -> LiveTVServerGuideRequest? {
        guard active, !imports.isPresentingRetainedRows else { return nil }
        let guideSources = serverGuideSourceIDs
        guard !guideSources.isEmpty else { return nil }
        return LiveTVServerGuideRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            references: imports.serverChannelReferences, enabledSourceIDs: guideSources,
            from: dataRange.start, to: dataRange.end,
            catalogRefreshes: Dictionary(uniqueKeysWithValues: imports.serverSources.compactMap { source in
                source.lastRefresh.map { (source.id, $0) }
            }),
            rowsAbove: rowsAbove, feeds: model.listingChannelIDs
        )
    }

    private var guideStart: Date {
        timeAnchor.addingTimeInterval(guideOffset)
    }

    private var scrollID: LiveTVGuideRowID? {
        get {
            viewport.untracked
        }
        nonmutating set { viewport.setRow(newValue) }
    }

    private func guideAnchorIndex(near top: LiveTVGuideRowID?) -> Int? {
        model.guideRowIndex(near: top ?? confirmedFocus?.rowID ?? selectedRowID)
    }

    private func cachedGuideRequest(top: LiveTVGuideRowID?, rowsAbove: Int, active: Bool) -> LiveTVGuideWindowRequest? {
        guard active, imports.supportsDurableCatalog else { return nil }
        return LiveTVGuideWindowRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            from: dataRange.start, to: dataRange.end,
            sources: imports.guideSources, enabledSourceIDs: imports.enabledSourceIDs,
            mappings: imports.mappingOverrides, rowsAbove: rowsAbove, feeds: model.listingChannelIDs
        )
    }

    private func libraryGuideRequest(top: LiveTVGuideRowID?, rowsAbove: Int, active: Bool) -> LiveTVLibraryGuideRequest? {
        guard active, let libraryCatalog, !libraryCatalog.channels.isEmpty else { return nil }
        return LiveTVLibraryGuideRequest(
            catalog: libraryCatalog, rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex(near: top),
            from: dataRange.start, to: dataRange.end, rowsAbove: rowsAbove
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
        guard let lastFocused else { return false }
        return LiveTVContentFocusHandoff.isRequired(
            guideHoldsFocus: confirmedFocus != nil, isPresented: isPresented, railActive: railActive,
            isRestoringFocus: isRestoringFocus, rememberedIsOnSelectedRow: lastFocused.rowID == selectedRowID,
            rememberedIsAvailable: lastFocused.isAvailable(in: model, from: guideStart, hours: guideHours))
    }

    private var restorationTarget: LiveTVBrowseFocus? {
        restoresPlaybackFocus ? playbackReturnTarget : browseReturnTarget
    }

    private var playbackReturnTarget: LiveTVBrowseFocus? {
        .returningToPlayback(
            in: model, selectedChannelID: selectedID, originRow: watchOrigin,
            from: guideStart, hours: guideHours
        )
    }

    private func completePendingFocus(_ id: LiveTVGuideRowID) {
        guard !isRestoringFocus, pendingFocus?.rowID == id else { return }
        #if DEBUG && os(tvOS)
        GuideNavigationProfileHook.verticalRoute?("submit row=\(id.channelID) repeated=\(focused == pendingFocus) alreadyConfirmed=\(confirmedFocus == pendingFocus) visible=\(nativeScroll.isVisible(id))")
        #endif
        setFocus(pendingFocus)
        pendingFocus = nil
    }

    private var touchSelection: LiveTVBrowseFocus? {
        nil
    }

    private func setFocus(_ target: LiveTVBrowseFocus?) {
        if let target { nativeScroll.focus(target) }
    }

    private struct GlassInputs: Hashable {
        let start: Date
        let hours: Int
        let width: CGFloat
        let rowHeight: CGFloat
        let fontSize: CGFloat
        let titleLines: Int
        let dataRange: DateInterval
        let gatesFocus: Bool
        let returnTarget: LiveTVBrowseFocus?
        let touchSelection: LiveTVBrowseFocus?
        let selectionAction: String?
        let selected: Set<String>
        let offersReminders: Bool
        let isLight: Bool
        let isRightToLeft: Bool
        let locale: Locale
        let timeZone: TimeZone
        let calendar: Calendar
        let isEnabled: Bool
        let animatesBars: Bool
        let actions: [Bool]
    }

    private func glassInputs(width: CGFloat, gatesFocus: Bool, returnTarget: LiveTVBrowseFocus?) -> AnyHashable {
        AnyHashable(GlassInputs(
            start: guideStart, hours: guideHours, width: width, rowHeight: guideRowHeight(width: width), fontSize: glassFontSize,
            titleLines: guideDensity.titleLines, dataRange: dataRange, gatesFocus: gatesFocus, returnTarget: gatesFocus ? returnTarget : nil,
            touchSelection: touchSelection,
            selectionAction: selectionAction.map { LiveTVDisplayText.resolve($0, locale: locale) }, selected: selectedChannelIDs,
            offersReminders: onProgramRemind != nil, isLight: palette.isLight,
            isRightToLeft: layoutDirection == .rightToLeft, locale: locale, timeZone: timeZone, calendar: calendar,
            isEnabled: isEnabled, animatesBars: !reduceMotion && !animationsPaused,
            actions: [renameChannel != nil, changeLogo != nil, previewChannel != nil, onChannelSelect != nil,
                      openLibraryItem != nil]))
    }

    private static func maxVisibleRows(count: Int) -> Int {
        max(1, min(LiveTVLayout.guideVisibleRows, count))
    }

    private func nativeRowRevision(
        _ row: LiveTVGuideRowID, width: CGFloat, gatesFocus: Bool, returnTarget focusReturnTarget: LiveTVBrowseFocus?
    ) -> PrototypeGuideRowRevision? {
        model.guideEntry(for: row).map { entry in
            PrototypeGuideRowRevision(
                entry: entry,
                showsSection: Self.showsSectionLabels
                    && entry.startsSection && entry.section != model.guideChannels.first?.section,
                programs: model.programs(for: row.channelID, from: guideStart, hours: guideHours),
                start: guideStart, hours: guideHours, now: model.now,
                width: width, gatesFocus: gatesFocus,
                returnTarget: gatesFocus && focusReturnTarget?.rowID == row ? focusReturnTarget : nil,
                favorite: model.favoriteIDs.contains(row.channelID),
                playing: model.playingChannelID == row.channelID,
                gapState: imports.gapState(
                    for: entry.channel, from: dataRange.start, to: dataRange.end),
                selectionAction: selectionAction,
                selectionMarked: selectedChannelIDs.contains(row.channelID),
                routesGlassPresentation: onChannelSelect != nil,
                reminders: onProgramRemind == nil ? [] : model.reminders.programIDs(on: row.channelID),
                searchMatches: model.searchGuideProgramIDs(on: row.channelID),
                page: timeline.page)
        }
    }

    private func glassRowInput(
        _ row: LiveTVGuideRowID, width: CGFloat, gatesFocus: Bool, returnTarget: LiveTVBrowseFocus?
    ) -> PrototypeGuideGlassRowInput? {
        guard let entry = model.guideEntry(for: row) else { return nil }
        let channel = entry.channel
        let programs = model.programs(for: channel.id, from: guideStart, hours: guideHours)
        let slots = programs.isEmpty ? [] : LiveTVGuideRow.drawnSlots(
            programs: programs, start: guideStart, span: guideSpan, width: width)
        let marked = selectedChannelIDs.contains(channel.id)
        var rowModel = PrototypeGuideGlassRowModel(
            row: row, channel: channel, programs: programs, slots: slots,
            start: guideStart, span: guideSpan, now: model.now, width: width,
            rowHeight: guideRowHeight(width: width),
            fontSize: glassFontSize,
            favorite: model.favoriteIDs.contains(channel.id),
            playing: model.playingChannelID == channel.id,
            gapState: imports.gapState(for: channel, from: dataRange.start, to: dataRange.end),
            selectionAction: selectionAction.map { marked ? "Show in Multiview" : $0 },
            selectionMarked: marked,
            offersReminders: onProgramRemind != nil,
            reminders: onProgramRemind == nil ? [] : model.reminders.programIDs(on: channel.id),
            searchMatches: model.searchGuideProgramIDs(on: channel.id),
            dimsUnmatched: model.searchGuide?.isComplete == true,
            channelMatches: model.searchGuideChannelMatches(channel.id),
            gatesFocus: gatesFocus,
            returnTarget: gatesFocus && returnTarget?.rowID == row ? returnTarget : nil,
            plate: PrototypeGuideGlassPlateModel(
                mark: stationMarks.read(channel), qualityBadge: channel.guideQualityBadgeText(),
                isLightTheme: palette.isLight),
            animatesBars: !reduceMotion && !animationsPaused,
            isRightToLeft: layoutDirection == .rightToLeft,
            isEnabled: isEnabled, locale: locale, timeZone: timeZone, calendar: calendar,
            titleLines: guideDensity.titleLines)
        if let selection = touchSelection, selection.rowID == row { rowModel.touchSelection = selection }
        var actions = PrototypeGuideGlassRowActions()
        actions.tune = { tune(row) }
        actions.details = details
        if channel.replayAvailability != nil { actions.replay = replay }
        actions.controls = openControls
        actions.top = { goToTop(scrollTo: nativeScroll.scrollTo) }
        actions.goToNow = goToNow
        actions.sources = openSources
        actions.guideTime = openGuideTime
        actions.toggleFavorite = { model.toggleFavoriteWithFeedback(channel.id) }
        if let renameChannel, channel.source == .iptv { actions.renameChannel = { renameChannel(channel) } }
        if let changeLogo, model.canChangeLogo(of: channel) { actions.changeLogo = { changeLogo(channel) } }
        actions.openLibraryItem = openLibraryItem
        actions.selectForPreview = previewChannel.map { action in { action(row) } }
        actions.onChannelSelect = onChannelSelect.map { action in { action(channel) } }
        actions.onProgramRemind = onProgramRemind.map { action in { program in action(channel, program) } }
        actions.logoModel = model
        return PrototypeGuideGlassRowInput(model: rowModel, actions: actions)
    }

    private func confirmFocus(_ target: LiveTVBrowseFocus, _ isFocused: Bool) {
        #if DEBUG && os(tvOS)
        if isFocused { GuideNavigationProfileHook.focus?(target) }
        #endif
        model.noteGuideInteraction()
        let previous = focusMemory.confirmedFocus
        let next = isFocused ? target : (previous == target ? nil : previous)
        guard next != previous else { return }
        if previous != nil, let next {
            focusMemory.confirmedFocus = next
            applyConfirmedFocus(next, quietly: true)
            return
        }
        confirmedFocus = next
        applyConfirmedFocus(next)
    }

    private func applyConfirmedFocus(_ target: LiveTVBrowseFocus?, quietly: Bool = false) {
        if hasFocus != (target != nil) { hasFocus = target != nil }
        if let target {
            if pendingFocus == target { pendingFocus = nil }
            switch target {
            case .channel, .channelContent:
                focusedProgram = nil
            case .program(let channelID, let programID, _):
                focusedProgram = model.programs(for: channelID, from: guideStart, hours: guideHours)
                    .first { $0.id == programID }
            }
            selectedID = target.channelID
            selectedRowID = target.rowID
            if !isEmbeddedInPlayer { imports.noteGuideFocus(target.channelID) }
            if quietly { focusMemory.lastFocused = target } else { lastFocused = target }
            if !restrictDirectionalEntry { restrictDirectionalEntry = true }
            if railActive { railActive = false }
            if isRestoringFocus, target == returnTarget {
                focusRestored(restoreFocusRequest)
            }
        }
    }

    private func restoreFocus(
        scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void,
        isVisible: (LiveTVGuideRowID) -> Bool = { _ in false },
        width: CGFloat
    ) async {
        guard isPresented, isRestoringFocus else { return }
        let request = restoreFocusRequest
        if restoresPlaybackFocus { revealCurrentTime(width: width) }
        guard let target = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        pendingFocus = nil
        restorationFallback = nil
        let mayScroll = guideFocusMayScroll
        let needsScroll = mayScroll && !isVisible(target.rowID)
        if needsScroll { scrollTo(target.rowID, .center) }
        if needsScroll && !reduceMotion { try? await Task.sleep(for: .milliseconds(340)) }
        else { await Task.yield() }
        guard !Task.isCancelled else { return }
        guard var latestTarget = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        if restoresPlaybackFocus { revealCurrentTime(width: width) }
        if mayScroll, latestTarget.rowID != target.rowID, !isVisible(latestTarget.rowID) {
            scrollTo(latestTarget.rowID, .center)
        }
        if !mayScroll, !isVisible(latestTarget.rowID) {
            if scrollID == nil { await waitForRow(latestTarget.rowID) }
            guard !Task.isCancelled else { return }
            if !isVisible(latestTarget.rowID), let row = scrollID, isVisible(row) {
                latestTarget = .defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
                restorationFallback = latestTarget
            }
        }
        await waitForRow(latestTarget.rowID)
        guard !Task.isCancelled else { return }
        setFocus(latestTarget)
        await waitForFocus(latestTarget)
        guard !Task.isCancelled else { return }
        if confirmedFocus == latestTarget {
            focusRestored(request)
            return
        }
        let fallback = LiveTVBrowseFocus.channel(latestTarget.channelID, section: latestTarget.rowID.section)
        restorationFallback = fallback
        if mayScroll, !isVisible(latestTarget.rowID) { scrollTo(latestTarget.rowID, .center) }
        await Task.yield()
        guard !Task.isCancelled else { return }
        HandoffDiagnostics.emit("LIVE_TV event=guideFocusFallback kind=channel")
        setFocus(fallback)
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
            guard !Task.isCancelled, !nativeScroll.hasVisibleCell(row, layingOut: true) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitForFocus(_ target: LiveTVBrowseFocus) async {
        for _ in 0..<8 {
            guard !Task.isCancelled, confirmedFocus != target else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func shiftScrolledTimeline(from old: Date, to new: Date) {
        guard guideOffset == 0, timelineOffset > 0, timeAnchor == old, new > old, guideWidth > 0 else { return }
        let shifted = LiveTVGuideClock.timelineAfterShift(
            anchor: old, offset: timelineOffset, newAnchor: new,
            pointsPerSecond: LiveTVLayout.timelineX(1, for: guideWidth))
        let apply = {
            timeAnchor = shifted.anchor
            setTimelineOffset(shifted.offset)
        }
        if reduceMotion || new.timeIntervalSince(old) > LiveTVGuideClock.slot { apply() }
        else { withAnimation(.easeInOut(duration: LiveTVGuideClock.shiftAnimationDuration), apply) }
    }

    private func refocusIfProgramLeftWindow() {
        guard guideStart == model.guideWindowStart,
              case .program(let channelID, let programID, let section)? = confirmedFocus,
              let focusedProgram, focusedProgram.id == programID, focusedProgram.end <= guideStart,
              let row = confirmedFocus?.rowID else { return }
        let target: LiveTVBrowseFocus = model.programToFocusAfterWindowShift(
            focusedProgramID: programID, channelID: channelID
        ).map { .program(channelID: channelID, programID: $0.id, section: section) }
            ?? .defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
        lastFocused = target
        pendingFocus = target
        setFocus(target)
    }

    private func revealCurrentTime(width: CGFloat) {
        if model.now < guideStart || model.now >= guideStart.addingTimeInterval(Double(guideHours) * 3_600) {
            goToNow()
        }
        let viewport = LiveTVLayout.viewportSeconds(for: width)
        let visibleStart = guideStart.addingTimeInterval(
            Double(timeline.offset / LiveTVLayout.timelineX(1, for: width))
        )
        let visibleEnd = visibleStart.addingTimeInterval(viewport)
        if model.now < visibleStart || model.now >= visibleEnd {
            setTimelineOffset(min(LiveTVLayout.maximumTimelineOffset(for: width, span: guideSpan), max(
                0, LiveTVLayout.timelineX(model.now.timeIntervalSince(guideStart) - viewport / 4, for: width)
            )))
        }
    }

    private static let initialGuideHours = Int(LiveTVLayout.timelineSpanSeconds / 3_600)
    private static let guideStepSeconds = LiveTVLayout.timelineSpanSeconds

    private var guideSpan: TimeInterval { TimeInterval(guideHours) * 3_600 }

    private static func extendGuideIfNeeded(at offset: CGFloat, width: CGFloat, hours: Binding<Int>, pages: CGFloat) {
        let span = TimeInterval(hours.wrappedValue) * 3_600
        guard width > 0, span < LiveTVLayout.maximumTimelineSpanSeconds else { return }
        let remaining = LiveTVLayout.maximumTimelineOffset(for: width, span: span) - offset
        guard remaining <= LiveTVLayout.timelineWidth(for: width) * pages else { return }
        hours.wrappedValue = min(
            Int(LiveTVLayout.maximumTimelineSpanSeconds / 3_600),
            hours.wrappedValue + Int(Self.guideStepSeconds / 3_600))
    }

    private func setTimelineOffset(_ offset: CGFloat, animated: Bool = false) {
        timeline.reset(to: offset, animated: animated)
        timelineOffset = offset
        timelineJump = PrototypeGuideTimelineJump(offset: offset, sequence: (timelineJump?.sequence ?? 0) + 1)
    }

    private func goToNow() {
        browsesTimeline = false
        model.alignGuideWindowToNow()
        timeAnchor = model.guideWindowStart
        guideOffset = 0
        guideHours = Self.initialGuideHours
        setTimelineOffset(0)
        if let row = selectedRowID, model.guideEntry(for: row) != nil {
            let target = LiveTVBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
            lastFocused = target
            pendingFocus = target
            setFocus(target)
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
            pendingFocus = .defaultContent(in: model, row: first.id, from: guideStart, hours: guideHours)
            setFocus(pendingFocus)
        } else {
            lastFocused = .defaultContent(in: model, row: first.id, from: guideStart, hours: guideHours)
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
            .frame(height: LiveTVLayout.guideSectionLabelHeight(fontSize: fontSize), alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct LiveTVTimeRuler: View {
    let start: Date
    let now: Date
    let width: CGFloat
    let timelineOffset: CGFloat
    var tickAnchor: CGFloat?
    var shiftAnimation: Animation?
    let section: LiveTVGuideSection
    let showsNowMarker: Bool
    var isLoading = false
    var span: TimeInterval = LiveTVLayout.timelineSpanSeconds
    @Environment(\.themePalette) private var palette
    @Environment(\.calendar) private var calendar
    @Environment(\.prototypeGuideSheetPlan) private var sheetPlan
    @Environment(\.layoutDirection) private var direction
    @ScaledMetric(relativeTo: .caption) private var scaledHeight: CGFloat = LiveTVLayout.rulerHeight

    private var height: CGFloat {
        sheetPlan?.rulerHeight ?? scaledHeight
    }

    var body: some View {
        HStack(alignment: .center, spacing: LiveTVLayout.columnGap) {
            Group {
                Color.clear.frame(height: height)
            }
            .frame(width: LiveTVLayout.stationWidth(for: width), alignment: .leading)
            GeometryReader { geometry in
                let tickWidth = geometry.size.width * 1_800 / LiveTVLayout.viewportSeconds(for: width)
                let ticks = visibleTicks(tickWidth: tickWidth)
                HStack(spacing: 0) {
                    Color.clear.frame(width: CGFloat(ticks.lowerBound) * tickWidth)
                    ForEach(ticks, id: \.self) { tick in
                        let time = start.addingTimeInterval(TimeInterval(tick * 1_800))
                        let lead = PrototypeGuideCellMetrics.rulerLabelLead(
                            offset: timelineOffset, tickX: CGFloat(tick) * tickWidth, tickWidth: tickWidth,
                            labelWidth: PrototypeGuideCellMetrics.rulerLabelWidth(fontSize: LiveTVLayout.rulerFontSize))
                        Text(time, format: calendar.startOfDay(for: time) == time
                            ? .dateTime.weekday(.abbreviated).hour().minute()
                            : .dateTime.hour().minute())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .font(PlozzTypography.font(size: LiveTVLayout.rulerFontSize, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.white.opacity(PrototypePlayingGlass.rulerInkOpacity))
                            .padding(.leading, LiveTVLayout.rulerLabelInset)
                            .padding(.leading, lead ?? 0)
                            .opacity(lead == nil ? 0 : 1)
                            .frame(width: tickWidth, alignment: .leading)
                    }
                }
                .frame(width: LiveTVLayout.timelineContentWidth(for: width, span: span), height: height,
                       alignment: .leading)
                .frame(width: geometry.size.width, alignment: .leading)
                .offset(x: direction == .rightToLeft ? timelineOffset : -timelineOffset)
                .animation(shiftAnimation, value: timelineOffset)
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
                if showsNowMarker && Self.drawsNowMarker {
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

    private static var drawsNowMarker: Bool {
        false
    }

    private func visibleTicks(tickWidth: CGFloat) -> Range<Int> {
        let count = Int(span / 1_800)
        guard tickWidth > 0, count > 0 else { return 0..<0 }
        let perScreen = Int(ceil(LiveTVLayout.viewportSeconds(for: width) / 1_800))
        let live = Int(max(0, timelineOffset) / tickWidth)
        let anchor = tickAnchor.map { Int(max(0, $0) / tickWidth) } ?? live
        let lower = min(count, max(0, min(anchor - perScreen, live)))
        return lower..<min(count, max(lower, anchor + perScreen * 2 + 1, live + perScreen + 1))
    }

    private var visibleDay: Date? {
        let seconds = timelineOffset / LiveTVLayout.timelineX(1, for: width)
        let leading = start.addingTimeInterval(seconds.isFinite ? TimeInterval(seconds) : 0)
        return calendar.isDate(leading, inSameDayAs: now) ? nil : leading
    }

    private var horizontalFade: (leading: CGFloat, trailing: CGFloat) {
        let fade = PrototypeGuideEdgeFade(
            logicalOffset: timelineOffset,
            maximumOffset: LiveTVLayout.maximumTimelineOffset(for: width, span: span))
        return fade.rulerStrengths
    }
}

struct LiveTVNowMarker: View {
    static let size = CGSize(width: 20, height: 12)
    static let rulerOffset = LiveTVLayout.gap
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
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    var body: some View {
        LiveTVProgramProgressShading(
            elapsedWidth: elapsedWidth, dimsRemaining: focused && focusStyle.usesSystemEffect
        )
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
    let controls: () -> Void
    let top: () -> Void
    let goToNow: () -> Void
    var focusChanged: (LiveTVBrowseFocus, Bool) -> Void = { _, _ in }
    var sources: () -> Void = {}
    var guideTime: () -> Void = {}
    var guideGapState: LiveTVGuideGapState?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var selectedTarget: LiveTVBrowseFocus?
    var selectForPreview: (() -> Void)?
    var onChannelSelect: (() -> Void)?
    var onProgramRemind: ((LiveTVProgram) -> Void)?
    var reminderProgramIDs: Set<String> = []
    var searchMatchIDs: Set<String> = []
    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = LiveTVLayout.rowHeight

    private var rowHeight: CGFloat {
        LiveTVLayout.rowHeight(for: width, scaledHeight: scaledRowHeight)
    }

    private var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    private func isFocusDisabled(_ target: LiveTVBrowseFocus) -> Bool {
        return railActive && returnTarget != target
    }

    enum Plane { case stationary, programmes }
    var plane: Plane = .stationary
    func inPlane(_ plane: Plane) -> Self {
        var copy = self
        copy.plane = plane
        return copy
    }

    var body: some View {
        if plane == .programmes { programmes }
        else { stationary }
    }

    private var stationary: some View {
        let timelineWidth = LiveTVLayout.timelineWidth(for: width)
        let viewportSeconds = LiveTVLayout.viewportSeconds(for: width)
        let cellGap = LiveTVLayout.cellGap
        return HStack(spacing: LiveTVLayout.columnGap) {
            LiveTVGuideStation(
                channel: channel, section: section,
                favorite: favorite, playing: playing, tune: tune, toggleFavorite: toggleFavorite,
                controls: controls, top: top, height: rowHeight,
                width: LiveTVLayout.stationWidth(for: width),
                focusChanged: { focusChanged(channelFocus, $0) },
                sources: sources, guideTime: programs.isEmpty ? nil : guideTime,
                selectionAction: selectionAction, selectionMarked: selectionMarked,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem,
                selectForPreview: selectForPreview, onSelect: onChannelSelect
            )
                .frame(width: LiveTVLayout.stationWidth(for: width))
                .focused(focus, equals: channelFocus)
                .liveTVFocusGate(isFocusDisabled(channelFocus))
            if programs.isEmpty {
                channelContent(
                    elapsedWidth: timelineWidth * now.timeIntervalSince(start) / viewportSeconds,
                    followsTimeline: true, viewportWidth: timelineWidth
                )
                    .frame(maxWidth: .infinity)
                    .padding(.trailing, cellGap)
            }
        }
        .frame(height: rowHeight)
    }

    private var programmes: some View {
        let timelineWidth = LiveTVLayout.timelineWidth(for: width)
        let viewportSeconds = LiveTVLayout.viewportSeconds(for: width)
        let cellGap = LiveTVLayout.cellGap
        return HStack(spacing: 0) {
            if !programs.isEmpty {
                ForEach(timelineItems(timelineWidth: timelineWidth, viewportSeconds: viewportSeconds)) { item in
                    if let slot = item.slot {
                        let gap = min(cellGap, item.width / 4)
                        let elapsed = timelineWidth * now.timeIntervalSince(slot.start) / viewportSeconds
                        if let program = slot.program {
                            programCell(
                                program, slot: slot, slotWidth: item.width, trailingGap: gap, elapsedWidth: elapsed)
                        } else if !Self.drawsGapCell(isEventSlot: channel.eventSlot != nil) {
                            Color.clear.frame(width: item.width, height: rowHeight)
                        } else {
                            channelContent(
                                slotID: slot.id,
                                elapsedWidth: elapsed, cellWidth: item.width - gap, viewportWidth: timelineWidth
                            )
                                .frame(width: item.width - gap)
                                .padding(.trailing, gap)
                                .frame(width: item.width, height: rowHeight)
                                .programSlotClip()
                        }
                    } else {
                        Color.clear.frame(width: item.width, height: rowHeight)
                    }
                }
            }
        }
        .frame(width: LiveTVLayout.timelineContentWidth(for: width, span: span), height: rowHeight)
    }

    private var channelFocus: LiveTVBrowseFocus {
        .channel(channel.id, section: section)
    }

    private func cellX(of slot: LiveTVGuideSlot) -> CGFloat {
        let seconds = LiveTVLayout.viewportSeconds(for: width)
        guard seconds > 0 else { return 0 }
        return LiveTVLayout.timelineWidth(for: width) * slot.start.timeIntervalSince(start) / seconds
    }

    static func drawsGapCell(isEventSlot: Bool) -> Bool { !isEventSlot }

    private struct TimelineItem: Identifiable {
        let id: String
        let slot: LiveTVGuideSlot?
        let width: CGFloat
    }

    private func timelineItems(timelineWidth: CGFloat, viewportSeconds: TimeInterval) -> [TimelineItem] {
        let slots = Self.drawnSlots(programs: programs, start: start, span: span, width: width)
        func slotWidth(_ slot: LiveTVGuideSlot) -> CGFloat {
            timelineWidth * slot.end.timeIntervalSince(slot.start) / viewportSeconds
        }
        guard timeline.pageWidth > 0 else {
            return slots.map { TimelineItem(id: $0.id, slot: $0, width: slotWidth($0)) }
        }
        let windowStart = start.addingTimeInterval(Double(timeline.page - 1) * viewportSeconds)
        let windowEnd = start.addingTimeInterval(Double(timeline.page + 3) * viewportSeconds)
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
        slotID: String? = nil, elapsedWidth: CGFloat = 0, followsTimeline: Bool = false,
        cellWidth: CGFloat? = nil, viewportWidth: CGFloat
    ) -> some View {
        let target = LiveTVBrowseFocus.channelContent(channel.id, slotID: slotID, section: section)
        return Button(action: tune) {
            LiveTVGuideGap(
                channelName: channel.name, height: rowHeight,
                cellWidth: cellWidth, isIdleEvent: channel.eventSlot?.isIdle == true
            )
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(PrototypeGuideCellStyle(
            tone: .noData, cellWidth: cellWidth ?? viewportWidth, elapsedWidth: 0,
            focusChanged: { focusChanged(target, $0) }))
        .focusEffectDisabled()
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
        .optionalContextMenu(isAttached: onChannelSelect == nil) {
            LiveTVChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite,
                primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem, channel: channel)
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

    private func programCell(
        _ program: LiveTVProgram, slot: LiveTVGuideSlot, slotWidth: CGFloat, trailingGap: CGFloat, elapsedWidth: CGFloat
    ) -> some View {
        let cell = slotWidth - trailingGap
        return Button {
            activate(program)
        } label: {
            LiveTVTimelineReader(timeline: timeline) { offset, shiftAnimation in
                let lead = PrototypeGuideCellMetrics.titleLead(offset: offset, cellX: cellX(of: slot), cellWidth: cell)
                PrototypeGuideCellTitle(
                    program: program, now: now, cellWidth: cell - lead, channelIsPlaying: playing,
                    reminder: onProgramRemind == nil ? nil : .init(isSet: reminderProgramIDs.contains(program.id)))
                    .padding(.leading, lead)
                    .animation(shiftAnimation, value: lead)
            }
                .padding(.horizontal, LiveTVLayout.cellInset)
                .frame(width: cell, height: LiveTVLayout.programHeight(in: rowHeight), alignment: .leading)
        }
        .buttonStyle(PrototypeGuideCellStyle(
            tone: PrototypeGuideTone(program: program, now: now), cellWidth: cell, elapsedWidth: elapsedWidth,
            clipsLeading: PrototypeGuideCellMetrics.continuesBeforeWindow(programStart: program.start, slotStart: slot.start),
            focusChanged: { focusChanged(programFocus(program.id), $0) }))
        .focusEffectDisabled()
        .overlay {
            if searchMatchIDs.contains(program.id) {
                PrototypeSearchGuideMark()
            }
        }
        .padding(.vertical, LiveTVLayout.programInset)
        .padding(.trailing, trailingGap)
        .frame(width: slotWidth, height: rowHeight)
        .programSlotClip()
        .focused(focus, equals: programFocus(program.id))
        .accessibilityIdentifier("live-tv-programme-\(program.id)")
        .disabled(isFocusDisabled(programFocus(program.id)))
        .optionalContextMenu(isAttached: onChannelSelect == nil) {
            Button("Program details", systemImage: "info.circle") { details(program) }
            if selectionAction == nil, let onProgramRemind, LiveTVProgramPhase(program: program, now: now) == .upcoming {
                let isSet = reminderProgramIDs.contains(program.id)
                Button(isSet ? LocalizedStringKey("Remove Reminder") : "Remind Me", systemImage: isSet ? "bell.slash" : "bell") {
                    onProgramRemind(program)
                }
            }
            LiveTVChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite,
                primaryTitle: selectionAction ?? "Play channel", isSelection: selectionAction != nil,
                libraryItem: channel.source == .plozz ? program.libraryItem : nil,
                openLibraryItem: openLibraryItem, channel: channel)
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
    }

    static func drawnSlots(
        programs: [LiveTVProgram], start: Date, span: TimeInterval, width: CGFloat
    ) -> [LiveTVGuideSlot] {
        let minimumWidth = max(LiveTVLayout.rowRadius * 2, LiveTVLayout.minimumCellWidth + LiveTVLayout.cellGap)
        let minimumDuration = LiveTVGuideTimeline.minimumDuration(
            viewportSeconds: LiveTVLayout.viewportSeconds(for: width),
            timelineWidth: Double(LiveTVLayout.timelineWidth(for: width)), minimumSlotWidth: Double(minimumWidth))
        let titleDuration = LiveTVGuideTimeline.minimumDuration(
            viewportSeconds: LiveTVLayout.viewportSeconds(for: width),
            timelineWidth: Double(LiveTVLayout.timelineWidth(for: width)),
            minimumSlotWidth: Double(PrototypeGuideCellMetrics.minimumTitleWidth + LiveTVLayout.cellGap))
        return LiveTVGuideTimeline.slots(
            programs: programs, from: start, to: start.addingTimeInterval(span), minimumDuration: minimumDuration,
            titleDuration: titleDuration)
    }

    private func activate(_ program: LiveTVProgram) {
        open(program)
    }

    private func open(_ program: LiveTVProgram) {
        switch LiveTVGuideCellSelection.action(for: program, now: now, picksChannel: selectionAction != nil) {
        case .tune: tune()
        case .details:
            if let onProgramRemind { onProgramRemind(program) } else { details(program) }
        case .nothing: break
        }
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
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var selectForPreview: (() -> Void)?
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    var onSelect: (() -> Void)?

    var body: some View {
        Group {
            if selectionAction != nil {
                Button(action: tune) { stationLabel }
                    .contextMenu {
                        LiveTVChannelActions(
                            favorite: favorite, play: tune, toggleFavorite: toggleFavorite,
                            primaryTitle: selectionAction ?? "Play channel", isSelection: true, channel: channel)
                    }
            } else if let onSelect {
                Button(action: onSelect) { stationMark }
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
        .buttonStyle(PrototypeGuidePlateStyle(focusChanged: focusChanged))
        .focusEffectDisabled()
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(Text("Channel \(channel.number)"))
        .accessibilityHint(Text(selectionAction ?? (selectForPreview == nil ? "Channel actions" : "Play channel")))
        .accessibilityAddTraits(playing || selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-\(section.rawValue)-\(channel.number)")
    }

    private var channelActions: some View {
        Group {
            LiveTVChannelActions(
                favorite: favorite, play: tune, toggleFavorite: toggleFavorite,
                libraryItem: libraryItem, openLibraryItem: openLibraryItem, channel: channel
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

    private var stationLabel: some View { stationMark }

    @ViewBuilder
    private var stationMark: some View {
        PrototypeGuidePlateContent(
            channel: channel,
            size: CGSize(
                width: width ?? LiveTVLayout.stationColumnWidth, height: height ?? LiveTVLayout.rowHeight)
        )
        .overlay(alignment: .topTrailing) { selectionBadge }
    }

    @ViewBuilder
    private var selectionBadge: some View {
        if selectionMarked {
            Image(systemName: "checkmark.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .black.opacity(0.8))
                .padding(10)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var usesNativeStationBackground: Bool {
        focusStyle.usesSystemEffect
    }
}

private struct LiveTVChannelActions: View {
    let favorite: Bool
    let play: () -> Void
    let toggleFavorite: () -> Void
    var primaryTitle: LocalizedStringResource = "Play channel"
    var isSelection = false
    var libraryItem: LibraryChannelItem?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var channel: LiveTVChannel?
    @Environment(\.renameGuideChannel) private var renameChannel
    @Environment(\.changeChannelLogo) private var changeLogo
    @Environment(\.showGuideChannelDetails) private var showDetails
    @Environment(\.addGuideChannelToMultiview) private var addToMultiview
    @Environment(LiveTVModel.self) private var logoModel: LiveTVModel?

    var body: some View {
        Button(action: play) {
            Label {
                Text(primaryTitle)
            } icon: {
                Image(systemName: isSelection ? "rectangle.split.2x2" : "play.fill")
            }
        }
        if !isSelection, let addToMultiview {
            Button("Add to Multiview", systemImage: "square.grid.2x2", action: addToMultiview)
        }
        Button(
            favorite ? "Remove from Favorites" : "Add to Favorites",
            systemImage: favorite ? "star.slash" : "star", action: toggleFavorite
        )
        if !isSelection, let channel, let showDetails {
            Button("Channel Details", systemImage: "info.circle") { showDetails(channel) }
        }
        if !isSelection, let libraryItem, let openLibraryItem {
            LibraryChannelNavigationButton(item: libraryItem, action: openLibraryItem)
        }
        if !isSelection, let channel, channel.source == .iptv, let renameChannel {
            Button("Rename Channel…", systemImage: "pencil") { renameChannel(channel) }
        }
        if !isSelection, let channel, let changeLogo, logoModel?.canChangeLogo(of: channel) == true {
            Button("Change Logo…", systemImage: "photo") { changeLogo(channel) }
        }
    }
}

struct LiveTVProgramLabel: View {
    let program: LiveTVProgram
    let now: Date
    var availableWidth: CGFloat? = nil
    var hasReminder = false
    @ScaledMetric(relativeTo: .subheadline) private var minimumTitleWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
            if let availableWidth, availableWidth < minimumTitleWidth {
                Image(systemName: "ellipsis").font(.caption)
            } else {
                HStack(spacing: 4) {
                    if hasReminder {
                        Image(systemName: "bell.fill")
                            .font(PlozzTypography.font(size: fontSize * 0.8, weight: .regular))
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("Reminder Set"))
                    }
                    Text(program.title).font(PlozzTypography.font(size: fontSize, weight: .regular))
                        .lineLimit(availableWidth == nil ? 2 : 1)
                }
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
    var cellWidth: CGFloat?
    var isIdleEvent = false
    @Environment(\.themePalette) private var palette
    @Environment(\.isFocused) private var isFocused
    @Environment(\.prototypeGuideFocusLit) private var focusLit
    private var focused: Bool { focusLit ?? isFocused }
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = LiveTVLayout.guideFontSize
    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
            if PrototypeGuideCellMetrics.showsTitle(cellWidth: cellWidth ?? .infinity) {
                Text(isIdleEvent ? "No event" : "No guide information")
                    .font(PlozzTypography.font(size: fontSize, weight: .medium))
                    .foregroundStyle(PrototypeGuideCellTitle.ink(tone: .ended, focused: focused).opacity(isIdleEvent && !focused ? 0.7 : 1))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, LiveTVLayout.cellInset)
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
    private(set) var shiftAnimation: Animation?
    @ObservationIgnored var pageWidth: CGFloat = 0 { didSet { updatePage() } }
    @ObservationIgnored var pageSeconds: TimeInterval = 0 { didSet { updatePage() } }
    private(set) var block = 0
    @ObservationIgnored var settled: ((CGFloat) -> Void)?
    @ObservationIgnored var moved: ((CGFloat) -> Void)?
    @ObservationIgnored var offsetChanged: ((CGFloat, Bool) -> Void)?
    var untrackedOffset: CGFloat { _offset }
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

    func reset(to value: CGFloat, animated: Bool = false) {
        commit?.cancel()
        commit = nil
        shiftAnimation = animated ? LiveTVLayout.timelineShiftAnimation : nil
        offset = value
        offsetChanged?(value, animated)
    }

    func scrolled(to value: CGFloat, animated: Bool = false) {
        shiftAnimation = animated ? LiveTVLayout.timelineShiftAnimation : nil
        offset = value
        offsetChanged?(value, animated)
        moved?(value)
        commit?.cancel()
        commit = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            self.settled?(self.offset)
        }
    }

    func stop() {
        commit?.cancel()
        commit = nil
        settled = nil
        moved = nil
        offsetChanged = nil
    }
}

struct PrototypeWholeGuideRows: ViewModifier {
    let isActive: Bool
    let pitch: CGFloat
    let gap: CGFloat
    var maxRows: Int?
    var roomChanged: ((CGFloat) -> Void)?

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .frame(height: isActive
                    ? LiveTVGuideCollectionLayout.wholeRowsHeight(
                        available: geometry.size.height, pitch: pitch, gap: gap, maxRows: maxRows)
                    : nil)
                .anchorPreference(key: PrototypeGuideListBoundsKey.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { roomChanged?($0) })
    }
}

struct LiveTVTimelineReader<Content: View>: View {
    let timeline: LiveTVTimelineScroll
    @ViewBuilder let content: (CGFloat, Animation?) -> Content

    var body: some View { content(timeline.offset, timeline.shiftAnimation) }
}


@MainActor
final class PrototypeBrowseFocusMemory {
    var lastFocused: LiveTVBrowseFocus?
    var confirmedFocus: LiveTVBrowseFocus?
}

@MainActor
@Observable
final class PrototypeGuideViewport {
    private(set) var rowID: LiveTVGuideRowID?
    var untracked: LiveTVGuideRowID? { _rowID }
    func setRow(_ row: LiveTVGuideRowID?) { if _rowID != row { rowID = row } }
}

struct PrototypeGuideLoads: View {
    enum Phase {
        case idle, visible
        case behindPlayer

        init(isPresented: Bool, isBehindPlayer: Bool, isSceneActive: Bool) {
            self = !isSceneActive ? .idle : isPresented ? .visible : isBehindPlayer ? .behindPlayer : .idle
        }
    }

    struct Requests {
        let saved: LiveTVServerGuideWork.Request?
        let server: LiveTVServerGuideWork.Request?
        let cached: LiveTVGuideWindowRequest?
        let library: LiveTVLibraryGuideRequest?
    }

    let viewport: PrototypeGuideViewport
    var guideChannelsRevision = 0
    var serverReferencesRevision = 0
    var isPresentingRetainedRows = false
    var serverGuideSourceIDs: Set<String> = []
    let requests: (LiveTVGuideRowID?) -> Requests
    let loadSaved: (LiveTVServerGuideRequest?) async -> Void
    let loadServer: (LiveTVServerGuideWork.Request, _ begin: () -> Bool, _ isLatest: () -> Bool) async -> Bool
    let loadRest: (LiveTVServerGuideRequest?) async -> Void
    let loadCached: (LiveTVGuideWindowRequest?) async -> Void
    let loadLibrary: (LiveTVLibraryGuideRequest?) async -> Void
    @State private var work = LiveTVServerGuideWork()
    @State private var completed: LiveTVServerGuideWork.Request?

    var body: some View {
        let current = requests(viewport.rowID)
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: current.server, initial: true) { _, request in work.update(request) }
            .task(id: current.saved) { await loadSaved(current.saved?.window) }
            .task(id: work.scheduled) {
                guard let scheduled = work.scheduled else { return }
                let finished = await loadServer(scheduled, { work.begin(scheduled) }, { work.latest == scheduled })
                guard !Task.isCancelled else { return }
                if finished { completed = scheduled }
                work.finish(scheduled)
            }
            .task(id: completed == current.server ? completed : nil) {
                await loadRest(completed == current.server ? completed?.window : nil)
            }
            .task(id: current.cached) { await loadCached(current.cached) }
            .task(id: current.library) { await loadLibrary(current.library) }
    }
}
#endif
