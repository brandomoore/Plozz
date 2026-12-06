import CoreUI
import CoreModels
import FeatureLiveTVCore
import SwiftUI

typealias PrototypeBrowseFocus = LiveTVGuideFocusTarget

struct PrototypeBrowser: View {
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    @Binding var selectedID: String?
    @Binding var selectedRowID: LiveTVGuideRowID?
    @Binding var railActive: Bool
    @Binding var focusedProgram: LiveTVPrototypeProgram?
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
    let details: (LiveTVPrototypeProgram) -> Void
    var replay: ((LiveTVPrototypeProgram) -> Void)? = nil
    let openControls: () -> Void
    let openSources: () -> Void
    let openGuideTime: () -> Void
    let openToolbar: (() -> Void)?
    let isLoading: Bool
    let loadFailed: Bool
    let reload: () -> Void
    var openChannelManagement: (() -> Void)?
    var hideChannel: ((LiveTVPrototypeChannel, LiveTVGuideRowID) -> Void)?
    var selectionAction: LocalizedStringResource?
    var selectedChannelIDs: Set<String> = []
    var libraryCatalog: PrototypeLibraryCatalogRevision?
    var loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var leadingExit: (() -> Void)?
    var isEmbeddedInPlayer = false
    var previewChannel: ((LiveTVGuideRowID) -> Void)?
    @State private var scrollID: LiveTVGuideRowID?
    @State private var pendingFocus: PrototypeBrowseFocus?
    @State private var restorationFallback: PrototypeBrowseFocus?
    @State private var verticalFade = PrototypeScrollFade()
    @State private var lastFocused: PrototypeBrowseFocus?
    @State private var confirmedFocus: PrototypeBrowseFocus?
    @State private var mountedRows = Set<LiveTVGuideRowID>()
    @State private var restrictDirectionalEntry = true
    @State private var usesNativeSpatialNavigation = false
    @State private var guideHours = Self.initialGuideHours
    @State private var guideWidth: CGFloat = 0
    @State private var timeline = PrototypeTimelineScroll()
    @State private var appliedPreparationRevision = 0
    @Environment(LiveTVGuidePreparationModel.self) private var guidePreparation: LiveTVGuidePreparationModel?
    #if os(tvOS)
    @State private var nativeScroll = PrototypeGuideScrollController()
    @ScaledMetric(relativeTo: .subheadline) private var nativeRowHeight = PrototypeLayout.rowHeight
    @ScaledMetric(relativeTo: .caption) private var nativeSectionFontSize = PrototypeLayout.sectionFontSize
    #endif
    @FocusState private var focused: PrototypeBrowseFocus?
    @FocusState private var recoveryFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.layoutDirection) private var layoutDirection

    private struct GuideWorkRequest: Equatable {
        let window: PrototypeServerGuideRequest?
        let preparationRevision: Int
    }

    var body: some View {
        let guideRequest = serverGuideRequest
        let cachedWindowRequest = cachedGuideRequest
        let generatedWindowRequest = libraryGuideRequest
        let preparationRevision = guidePreparation?.completionRevision ?? 0
        GeometryReader { geometry in
            let focusReturnTarget = returnTarget
            VStack(spacing: PrototypeLayout.rulerGap) {
                if !model.guideChannels.isEmpty || isLoading {
                    if geometry.size.width > 0 {
                        PrototypeTimelineReader(timeline: timeline) { offset in
                            PrototypeTimeRuler(
                                start: guideStart, now: model.now, width: geometry.size.width,
                                timelineOffset: offset, section: currentSection,
                                showsNowMarker: !isLoading, isLoading: isLoading, span: guideSpan
                            )
                        }
                        .prototypeFocusGate(railActive || isRestoringFocus)
                    } else {
                        PrototypeGuideSectionLabel(section: currentSection)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if isLoading {
                    PrototypeGuideSkeletonRows(width: geometry.size.width)
                } else if model.channels.isEmpty && loadFailed {
                    ContentUnavailableView {
                        Label("Channels unavailable", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("Check your connection or open TV Sources to review what needs attention.")
                    } actions: {
                        Button("Retry", action: reload).buttonStyle(PrototypeButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(PrototypeButtonStyle())
                    }
                } else if model.channels.isEmpty {
                    ContentUnavailableView {
                        Label("No channels available", systemImage: "antenna.radiowaves.left.and.right")
                    } description: {
                        Text("Your enabled sources haven't provided any channels. Open TV Sources to check their status or add another source.")
                    } actions: {
                        Button("Refresh channels", action: reload).buttonStyle(PrototypeButtonStyle())
                            .focused($recoveryFocused)
                        Button(action: openSources) { Text(SettingsCopy.tvSources) }
                            .buttonStyle(PrototypeButtonStyle())
                    }
                } else if allChannelsHidden {
                    ContentUnavailableView {
                        Label("All channels are hidden", systemImage: "eye.slash")
                    } description: {
                        Text("Your channels are still saved. Review Hidden channels to show them again.")
                    } actions: {
                        if let openChannelManagement {
                            Button("Manage channels", action: openChannelManagement)
                                .buttonStyle(PrototypeButtonStyle())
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
                            .buttonStyle(PrototypeButtonStyle(surface: .guide))
                            .focusEffectDisabled()
                    }
                } else {
                    #if os(tvOS)
                    let gatesFocus = (railActive && restrictDirectionalEntry)
                        || isRestoringFocus || requiresContentFocusHandoff
                    PrototypeNativeGuideList(
                        rows: model.guideRowIDs,
                        rowHeight: PrototypeLayout.rowHeight(for: geometry.size.width, scaledHeight: nativeRowHeight)
                            + PrototypeLayout.rowGap,
                        sectionHeight: PrototypeLayout.guideSectionLabelHeight(fontSize: nativeSectionFontSize)
                            + PrototypeLayout.smallGap + PrototypeLayout.sectionLabelGap,
                        scrollController: nativeScroll,
                        scrolled: { row, offset in
                            if scrollID != row { scrollID = row }
                            let fade = PrototypeScrollFade(before: offset)
                            if verticalFade != fade { verticalFade = fade }
                        },
                        revision: { row in
                            model.guideEntry(for: row).map { entry in
                                PrototypeGuideRowRevision(
                                    entry: entry,
                                    showsSection: entry.startsSection && entry.section != model.guideChannels.first?.section,
                                    programs: model.programs(for: row.channelID, from: guideStart, hours: guideHours),
                                    start: guideStart, hours: guideHours, now: model.now,
                                    width: geometry.size.width, gatesFocus: gatesFocus,
                                    returnTarget: gatesFocus && focusReturnTarget?.rowID == row ? focusReturnTarget : nil,
                                    favorite: model.favoriteIDs.contains(row.channelID),
                                    playing: model.playingChannelID == row.channelID,
                                    gapState: imports.gapState(
                                        for: entry.channel, from: dataRange.start, to: dataRange.end),
                                    selectionAction: selectionAction,
                                    selectionMarked: selectedChannelIDs.contains(row.channelID),
                                    canHide: hideChannel != nil,
                                    canOfferReplay: replay != nil,
                                    focusPolicy: rowFocusPolicy(for: row))
                            }
                        },
                        horizontalNavigation: useNativeNavigation,
                        leadingExit: leadingExit
                    ) { row in
                        if let entry = model.guideEntry(for: row) {
                            guideRow(
                                entry, width: geometry.size.width, returnTarget: focusReturnTarget,
                                scrollTo: nativeScroll.scrollTo)
                                .padding(.bottom, PrototypeLayout.rowGap)
                        }
                    }
                    .verticalEdgeFadeMask(
                        fadeHeight: PrototypeLayout.verticalFade,
                        topStrength: verticalFade.leading, bottomStrength: 0)
                    .onChange(of: topRequest) { _, _ in
                        goToTop(scrollTo: nativeScroll.scrollTo, movesFocus: !railActive)
                    }
                    .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                        await restoreFocus(scrollTo: nativeScroll.scrollTo, width: geometry.size.width)
                    }
                    #else
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: PrototypeLayout.rowGap) {
                                ForEach(model.guideChannels) { entry in
                                    guideRow(entry, width: geometry.size.width, returnTarget: focusReturnTarget) {
                                        proxy.scrollTo($0, anchor: $1)
                                    }
                                }
                            }
                            .scrollTargetLayout()
                            .padding(.top, PrototypeLayout.sectionLabelGap)
                        }
                        .scrollIndicators(.hidden)
                        .verticalEdgeFadeMask(
                            fadeHeight: PrototypeLayout.verticalFade,
                            topStrength: verticalFade.leading,
                            // Fades into the tab bar while there's more below.
                            bottomStrength: verticalFade.trailing
                        )
                        .onScrollGeometryChange(for: PrototypeScrollFade.self) { geometry in
                            PrototypeScrollFade(
                                before: geometry.contentOffset.y + geometry.contentInsets.top,
                                after: geometry.contentSize.height
                                    - (geometry.contentOffset.y + geometry.containerSize.height)
                            )
                        } action: { _, fade in
                            verticalFade = fade
                        }
                        .scrollPosition(id: $scrollID, anchor: .top)
                        .onChange(of: topRequest) { _, _ in
                            goToTop { proxy.scrollTo($0, anchor: $1) }
                        }
                        .task(id: isPresented && isRestoringFocus ? restoreFocusRequest : -1) {
                            await restoreFocus(
                                scrollTo: { proxy.scrollTo($0, anchor: $1) }, width: geometry.size.width)
                        }
                    }
                    #endif
                }
            }
            .onChange(of: geometry.size.width, initial: true) { old, new in
                guideWidth = new
                timeline.pageWidth = PrototypeLayout.timelineWidth(for: new)
                timeline.pageSeconds = PrototypeLayout.viewportSeconds(for: new)
                // Keep the same programme time at the leading edge.
                let seconds = (old > 0 ? timeline.offset : timelineOffset)
                    / PrototypeLayout.timelineX(1, for: old > 0 ? old : new)
                let adjustedOffset = max(0, PrototypeLayout.timelineX(seconds.isFinite ? seconds : 0, for: new))
                guideHours = max(guideHours, PrototypeLayout.hoursCoveringTimelineOffset(adjustedOffset, for: new))
                setTimelineOffset(min(
                    PrototypeLayout.maximumTimelineOffset(for: new, span: guideSpan),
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
            guideHours = PrototypeLayout.hoursCoveringTimelineOffset(timelineOffset, for: guideWidth)
        }
        .onChange(of: timelineOffset, initial: true) { _, value in
            // Now, guide time and bookmarks move the guide from outside.
            if abs(timeline.offset - value) >= 1 {
                guideHours = max(guideHours, PrototypeLayout.hoursCoveringTimelineOffset(value, for: guideWidth))
                timeline.offset = value
            }
        }
        .padding(.leading, PrototypeLayout.guideInset)
        #if os(iOS)
        .padding(.top, isEmbeddedInPlayer ? 0 : PrototypeLayout.guideInset)
        #else
        .padding(.top, PrototypeLayout.guideInset)
        #endif
        .padding(.trailing, PrototypeLayout.guideTrailingInset)
        .background {
            #if os(iOS)
            if !isEmbeddedInPlayer { PrototypeGuideSurface() }
            #else
            PrototypeGuideSurface()
            #endif
        }
        .clipShape(PrototypeLayout.guideShape)
        #if os(tvOS)
        .focusSection()
        .onExitCommand(perform: openToolbar.map { action in
            { if !isRestoringFocus { action() } }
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
                    focusedProgram = model.programs(for: channelID, from: guideStart, hours: guideHours)
                        .first { $0.id == programID }
                }
                selectedID = target.channelID
                selectedRowID = target.rowID
                lastFocused = target
                restrictDirectionalEntry = true
                railActive = false
                if isRestoringFocus, target == returnTarget {
                    focusRestored(restoreFocusRequest)
                }
            }
        }
        #if os(iOS)
        .onChange(of: selectedRowID) { _, row in
            // A tapped cell is already on screen; only follow selections made
            // elsewhere (search, playback return) so the guide stays put.
            guard row != confirmedFocus?.rowID else { return }
            scrollID = row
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
                    focused = lastFocused
                }
            }
        }
        .onChange(of: browseReturnTarget) { _, target in
            guard requiresContentFocusHandoff, let target else { return }
            pendingFocus = target
            focused = target
        }
        .task(id: GuideWorkRequest(window: guideRequest, preparationRevision: preparationRevision)) {
            guard let guideRequest else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            // Block by block, so extending the guide fetches only the new hours
            // instead of re-requesting the whole span as one partly loaded chunk.
            var blockStart = guideRequest.from
            let force = appliedPreparationRevision != preparationRevision
            while blockStart < guideRequest.to, !Task.isCancelled {
                let blockEnd = min(guideRequest.to, blockStart.addingTimeInterval(Self.guideStepSeconds))
                await imports.reloadServerGuides(
                    channelIDs: guideRequest.channels.map(\.id),
                    from: blockStart, to: blockEnd, into: model, force: force
                )
                blockStart = blockEnd
            }
            if !Task.isCancelled { appliedPreparationRevision = preparationRevision }
        }
        .task(id: cachedWindowRequest) {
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
        .task(id: generatedWindowRequest) {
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
        .onDisappear { hasFocus = false }
    }

    private struct PrototypeGuideRowRevision: Equatable {
        let entry: LiveTVGuideChannel
        let showsSection: Bool
        let programs: [LiveTVPrototypeProgram]
        let start: Date
        let hours: Int
        let now: Date
        let width: CGFloat
        let gatesFocus: Bool
        let returnTarget: PrototypeBrowseFocus?
        let favorite: Bool
        let playing: Bool
        let gapState: LiveTVGuideGapState
        let selectionAction: LocalizedStringResource?
        let selectionMarked: Bool
        let canHide: Bool
        let canOfferReplay: Bool
        let focusPolicy: LiveTVGuideRowFocusPolicy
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

    private func guideRow(
        _ entry: LiveTVGuideChannel, width: CGFloat, returnTarget: PrototypeBrowseFocus?,
        scrollTo: @escaping (LiveTVGuideRowID, UnitPoint) -> Void
    ) -> some View {
        let channel = entry.channel
        return VStack(alignment: .leading, spacing: PrototypeLayout.sectionLabelGap) {
            if entry.startsSection, entry.section != model.guideChannels.first?.section {
                PrototypeGuideSectionLabel(section: entry.section)
                    #if os(tvOS)
                    .padding(.top, PrototypeLayout.smallGap)
                    #endif
            }
            PrototypeGuideRow(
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
                tune: { tune(entry.id) }, details: details, replay: selectionAction == nil ? replay : nil,
                controls: openControls,
                top: { goToTop(scrollTo: scrollTo) }, goToNow: goToNow,
                focusChanged: confirmFocus, sources: openSources, guideTime: openGuideTime,
                hide: hideChannel.map { action in { action(channel, entry.id) } },
                guideGapState: imports.gapState(for: channel, from: dataRange.start, to: dataRange.end),
                selectionAction: selectionAction.map {
                    selectedChannelIDs.contains(channel.id) ? "Show in Multiview" : $0
                },
                selectionMarked: selectedChannelIDs.contains(channel.id),
                openLibraryItem: openLibraryItem,
                focusPolicy: rowFocusPolicy(for: entry.id),
                horizontalNavigation: useNativeNavigation,
                selectedTarget: touchSelection,
                selectForPreview: previewChannel.map { action in { action(entry.id) } }
            )
        }
        .id(entry.id)
        .onAppear {
            mountedRows.insert(entry.id)
            completePendingFocus(entry.id)
        }
        .onDisappear { mountedRows.remove(entry.id) }
    }

    private var serverGuideRequest: PrototypeServerGuideRequest? {
        guard isPresented, scenePhase == .active else { return nil }
        let guideSources = Set(imports.serverSources.filter {
            $0.source.isEnabled && $0.availability?.supportsGuide == true
                && $0.guideFailure != .permissionDenied
        }.map(\.id))
        guard !guideSources.isEmpty else { return nil }
        return PrototypeServerGuideRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            references: imports.serverChannelReferences, enabledSourceIDs: guideSources,
            from: dataRange.start, to: dataRange.end
        )
    }

    private var guideStart: Date {
        timeAnchor.addingTimeInterval(guideOffset)
    }

    private var guideAnchorIndex: Int? {
        model.guideRowIndex(near: scrollID ?? confirmedFocus?.rowID ?? selectedRowID)
    }

    private var cachedGuideRequest: PrototypeGuideWindowRequest? {
        guard isPresented, scenePhase == .active, imports.supportsDurableCatalog else { return nil }
        return PrototypeGuideWindowRequest(
            rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            from: dataRange.start, to: dataRange.end,
            sources: imports.guideSources, enabledSourceIDs: imports.enabledSourceIDs,
            mappings: imports.mappingOverrides
        )
    }

    private var libraryGuideRequest: PrototypeLibraryGuideRequest? {
        guard isPresented, scenePhase == .active, let libraryCatalog, !libraryCatalog.channels.isEmpty else { return nil }
        return PrototypeLibraryGuideRequest(
            catalog: libraryCatalog, rows: model.guideRowIDs,
            anchorIndex: guideAnchorIndex,
            from: dataRange.start, to: dataRange.end
        )
    }

    /// Listings are loaded for the six-hour block being viewed and the blocks
    /// either side, not the whole browsable span, so a long guide keeps a
    /// bounded amount of data live and each move loads only what it reaches.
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

    private var returnTarget: PrototypeBrowseFocus? {
        if isRestoringFocus { return restorationFallback ?? restorationTarget }
        return browseReturnTarget
    }

    private var browseReturnTarget: PrototypeBrowseFocus? {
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

    private var restorationTarget: PrototypeBrowseFocus? {
        restoresPlaybackFocus ? playbackReturnTarget : browseReturnTarget
    }

    private var playbackReturnTarget: PrototypeBrowseFocus? {
        .returningToPlayback(
            in: model, selectedChannelID: selectedID, originRow: watchOrigin,
            from: guideStart, hours: guideHours
        )
    }

    private func completePendingFocus(_ id: LiveTVGuideRowID) {
        guard !isRestoringFocus, pendingFocus?.rowID == id else { return }
        focused = pendingFocus
        pendingFocus = nil
    }

    /// On touch, the last thing tapped is the selection the info bar shows.
    private var touchSelection: PrototypeBrowseFocus? {
        #if os(iOS)
        confirmedFocus
        #else
        nil
        #endif
    }

    private func confirmFocus(_ target: PrototypeBrowseFocus, _ isFocused: Bool) {
        if isFocused { confirmedFocus = target }
        else if confirmedFocus == target { confirmedFocus = nil }
    }

    private func restoreFocus(scrollTo: (LiveTVGuideRowID, UnitPoint) -> Void, width: CGFloat) async {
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
        scrollTo(target.rowID, .center)
        if reduceMotion { await Task.yield() }
        else { try? await Task.sleep(for: .milliseconds(340)) }
        guard !Task.isCancelled else { return }
        guard let latestTarget = restorationTarget else {
            railActive = false
            focusRestored(request)
            return
        }
        if restoresPlaybackFocus { revealCurrentTime(width: width) }
        if latestTarget.rowID != target.rowID {
            scrollTo(latestTarget.rowID, .center)
        }
        await waitForRow(latestTarget.rowID)
        guard !Task.isCancelled else { return }
        focused = latestTarget
        await waitForFocus(latestTarget)
        guard !Task.isCancelled else { return }
        if confirmedFocus == latestTarget {
            focusRestored(request)
            return
        }
        let fallback = PrototypeBrowseFocus.channel(latestTarget.channelID, section: latestTarget.rowID.section)
        restorationFallback = fallback
        scrollTo(latestTarget.rowID, .center)
        await Task.yield()
        guard !Task.isCancelled else { return }
        HandoffDiagnostics.emit("LIVE_TV event=guideFocusFallback kind=channel")
        focused = fallback
        await waitForFocus(fallback)
        guard !Task.isCancelled else { return }
        if confirmedFocus != fallback {
            HandoffDiagnostics.emit("LIVE_TV event=guideFocusRestore result=unconfirmed")
            // A failed handoff must not strand directional focus on the sidebar.
            restrictDirectionalEntry = false
        }
        railActive = false
        focusRestored(request)
    }

    private func waitForRow(_ row: LiveTVGuideRowID) async {
        for _ in 0..<10 {
            guard !Task.isCancelled, !mountedRows.contains(row) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func waitForFocus(_ target: PrototypeBrowseFocus) async {
        for _ in 0..<8 {
            guard !Task.isCancelled, confirmedFocus != target else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func revealCurrentTime(width: CGFloat) {
        usesNativeSpatialNavigation = false
        if model.now < guideStart || model.now >= guideStart.addingTimeInterval(Double(guideHours) * 3_600) {
            goToNow()
        }
        let viewport = PrototypeLayout.viewportSeconds(for: width)
        let visibleStart = guideStart.addingTimeInterval(
            Double(timeline.offset / PrototypeLayout.timelineX(1, for: width))
        )
        let visibleEnd = visibleStart.addingTimeInterval(viewport)
        if model.now < visibleStart || model.now >= visibleEnd {
            setTimelineOffset(min(PrototypeLayout.maximumTimelineOffset(for: width, span: guideSpan), max(
                0, PrototypeLayout.timelineX(model.now.timeIntervalSince(guideStart) - viewport / 4, for: width)
            )))
        }
    }

    private static let initialGuideHours = Int(PrototypeLayout.timelineSpanSeconds / 3_600)
    private static let guideStepSeconds = PrototypeLayout.timelineSpanSeconds

    private var guideSpan: TimeInterval { TimeInterval(guideHours) * 3_600 }

    /// Adds the next six hours once the viewer is within a screen of the end,
    /// so listings are requested before they are reached.
    private static func extendGuideIfNeeded(at offset: CGFloat, width: CGFloat, hours: Binding<Int>) {
        let span = TimeInterval(hours.wrappedValue) * 3_600
        guard width > 0, span < PrototypeLayout.maximumTimelineSpanSeconds else { return }
        let remaining = PrototypeLayout.maximumTimelineOffset(for: width, span: span) - offset
        guard remaining <= PrototypeLayout.timelineWidth(for: width) else { return }
        hours.wrappedValue = min(
            Int(PrototypeLayout.maximumTimelineSpanSeconds / 3_600),
            hours.wrappedValue + Int(Self.guideStepSeconds / 3_600))
    }

    /// Moves the rows and the owner's committed offset together, so a pending
    /// scroll commit can't restore where the guide was.
    private func setTimelineOffset(_ offset: CGFloat) {
        timeline.offset = offset
        timelineOffset = offset
    }

    private func goToNow() {
        usesNativeSpatialNavigation = false
        timeAnchor = Date(timeIntervalSince1970: floor(model.now.timeIntervalSince1970 / 1_800) * 1_800)
        guideOffset = 0
        guideHours = Self.initialGuideHours
        setTimelineOffset(0)
        if let row = selectedRowID, model.guideEntry(for: row) != nil {
            let target = PrototypeBrowseFocus.defaultContent(in: model, row: row, from: guideStart, hours: guideHours)
            lastFocused = target
            pendingFocus = target
            focused = target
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
            focused = pendingFocus
        }
    }
}

struct PrototypeGuideSectionLabel: View {
    let section: LiveTVGuideSection
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .caption) private var fontSize = PrototypeLayout.sectionFontSize

    var body: some View {
        Text(section.title)
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(palette.secondaryText)
            .lineLimit(1).minimumScaleFactor(0.8)
            .padding(.horizontal, PrototypeLayout.rowInset)
            #if os(tvOS)
            .frame(height: PrototypeLayout.guideSectionLabelHeight(fontSize: fontSize), alignment: .leading)
            #else
            .frame(minHeight: PrototypeLayout.sectionLabelHeight, alignment: .leading)
            #endif
            .accessibilityAddTraits(.isHeader)
    }
}

struct PrototypeTimeRuler: View {
    let start: Date
    let now: Date
    let width: CGFloat
    let timelineOffset: CGFloat
    let section: LiveTVGuideSection
    let showsNowMarker: Bool
    var isLoading = false
    var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    @Environment(\.themePalette) private var palette
    @Environment(\.calendar) private var calendar
    @ScaledMetric(relativeTo: .caption) private var height: CGFloat = PrototypeLayout.rulerHeight

    var body: some View {
        HStack(alignment: .center, spacing: PrototypeLayout.columnGap) {
            Group {
                if isLoading {
                    PrototypeSkeletonText(font: .caption, fraction: 0.6)
                        .padding(.horizontal, PrototypeLayout.rowInset)
                        .frame(height: height)
                } else {
                    PrototypeGuideSectionLabel(section: section)
                }
            }
            .frame(width: PrototypeLayout.stationWidth(for: width), alignment: .leading)
            GeometryReader { geometry in
                let tickWidth = geometry.size.width * 1_800 / PrototypeLayout.viewportSeconds(for: width)
                let ticks = visibleTicks(tickWidth: tickWidth)
                HStack(spacing: 0) {
                    // Only labels around the visible time are built; the rest is space.
                    Color.clear.frame(width: CGFloat(ticks.lowerBound) * tickWidth)
                    ForEach(ticks, id: \.self) { tick in
                        let time = start.addingTimeInterval(TimeInterval(tick * 1_800))
                        // Midnight carries the new day's name.
                        Text(time, format: calendar.startOfDay(for: time) == time
                            ? .dateTime.weekday(.abbreviated).hour().minute()
                            : .dateTime.hour().minute())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            #if os(iOS)
                            .padding(.leading, PrototypeLayout.rowInset)
                            #endif
                            .frame(width: tickWidth, alignment: .leading)
                    }
                }
                .frame(height: height)
                .offset(x: -timelineOffset)
            }
            .frame(height: height)
            .horizontalEdgeFadeMask(
                fadeWidth: PrototypeLayout.horizontalFade,
                leadingStrength: horizontalFade.leading,
                trailingStrength: horizontalFade.trailing
            )
            .overlay(alignment: .leading) {
                // Once browsing leaves today, the day stays pinned at the start.
                if let visibleDay, !isLoading {
                    Text(visibleDay, format: .dateTime.weekday(
                        PrototypeLayout.isCompact(width) ? .abbreviated : .wide))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .padding(.horizontal, PrototypeLayout.rowInset)
                        .frame(maxHeight: .infinity)
                        .background(Capsule().fill(palette.cardOpaqueSurface))
                }
            }
            .overlay(alignment: .bottom) {
                if showsNowMarker {
                    PrototypeNowMarker(
                        start: start, now: now, timelineOffset: timelineOffset,
                        viewportSeconds: PrototypeLayout.viewportSeconds(for: width),
                        timelineWidth: PrototypeLayout.timelineWidth(for: width)
                    )
                        .offset(y: PrototypeNowMarker.rulerOffset)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(palette.primaryText)
    }

    /// Half-hour ticks from a screen before the visible time to a screen after it.
    private func visibleTicks(tickWidth: CGFloat) -> Range<Int> {
        let count = Int(span / 1_800)
        guard tickWidth > 0, count > 0 else { return 0..<0 }
        let perScreen = Int(ceil(PrototypeLayout.viewportSeconds(for: width) / 1_800))
        let first = Int(max(0, timelineOffset) / tickWidth)
        let lower = min(count, max(0, first - perScreen))
        return lower..<min(count, first + perScreen * 2 + 1)
    }

    /// The day at the visible timeline's leading edge, when it isn't today.
    private var visibleDay: Date? {
        let seconds = timelineOffset / PrototypeLayout.timelineX(1, for: width)
        let leading = start.addingTimeInterval(seconds.isFinite ? TimeInterval(seconds) : 0)
        return calendar.isDate(leading, inSameDayAs: now) ? nil : leading
    }

    private var horizontalFade: PrototypeScrollFade {
        return PrototypeScrollFade(
            before: timelineOffset,
            after: PrototypeLayout.maximumTimelineOffset(for: width, span: span) - timelineOffset,
            distance: PrototypeLayout.horizontalFade
        )
    }
}

struct PrototypeNowMarker: View {
    #if os(iOS)
    // Small enough to sit inside the touch ruler, under its times, instead of
    // hanging down over the first row.
    static let size = CGSize(width: 12, height: 7)
    static let rulerOffset: CGFloat = 0
    #else
    static let size = CGSize(width: 20, height: 12)
    static let rulerOffset = PrototypeLayout.gap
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
            // Use the row's time scale, not the ruler's in-flight presentation width.
            let x = timelineWidth * now.timeIntervalSince(start) / viewportSeconds - timelineOffset
            if x >= 0, x <= geometry.size.width {
                Image(systemName: "arrowtriangle.down.fill")
                    .resizable()
                    .foregroundStyle(palette.primaryText)
                    .frame(width: Self.size.width, height: Self.size.height)
                    .shadow(color: .black.opacity(contrast == .increased ? 0.95 : 0.65), radius: 1, y: 1)
                    // The guide animates its origin. Don't interpolate this local offset a second time.
                    .transformEffect(CGAffineTransform(translationX: x - Self.size.width / 2, y: 0))
            }
        }
        .frame(height: Self.size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeElapsedProgramFill: View {
    let elapsedWidth: CGFloat
    @Environment(\.isFocused) private var focused
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    var body: some View {
        #if os(tvOS)
        PrototypeProgramProgressShading(
            elapsedWidth: elapsedWidth, dimsRemaining: focused && focusStyle.usesSystemEffect
        )
        #else
        PrototypeProgramProgressShading(elapsedWidth: elapsedWidth, dimsRemaining: false)
        #endif
    }
}

struct PrototypeProgramProgressShading: View {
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
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeGuideRow: View {
    let channel: LiveTVPrototypeChannel
    var section: LiveTVGuideSection = .channels
    let programs: [LiveTVPrototypeProgram]
    let start: Date
    let now: Date
    let width: CGFloat
    var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    let timeline: PrototypeTimelineScroll
    let focus: FocusState<PrototypeBrowseFocus?>.Binding
    let railActive: Bool
    let returnTarget: PrototypeBrowseFocus?
    let favorite: Bool
    let playing: Bool
    let toggleFavorite: () -> Void
    let tune: () -> Void
    let details: (LiveTVPrototypeProgram) -> Void
    var replay: ((LiveTVPrototypeProgram) -> Void)? = nil
    let controls: () -> Void
    let top: () -> Void
    let goToNow: () -> Void
    var focusChanged: (PrototypeBrowseFocus, Bool) -> Void = { _, _ in }
    var sources: () -> Void = {}
    var guideTime: () -> Void = {}
    var hide: (() -> Void)?
    var guideGapState: LiveTVGuideGapState?
    var selectionAction: LocalizedStringResource?
    var selectionMarked = false
    var openLibraryItem: ((LibraryChannelItem) -> Void)?
    var focusPolicy: LiveTVGuideRowFocusPolicy?
    var horizontalNavigation: () -> Void = {}
    /// What the viewer picked by touch, which has no focus to show it with.
    var selectedTarget: PrototypeBrowseFocus?
    var selectForPreview: (() -> Void)?
    @ScaledMetric(relativeTo: .subheadline) private var scaledRowHeight: CGFloat = PrototypeLayout.rowHeight

    private var rowHeight: CGFloat {
        PrototypeLayout.rowHeight(for: width, scaledHeight: scaledRowHeight)
    }

    private var viewportSeconds: TimeInterval { PrototypeLayout.viewportSeconds(for: width) }

    private var currentLibraryItem: LibraryChannelItem? {
        guard channel.source == .plozz else { return nil }
        return programs.first { $0.start <= now && now < $0.end }?.libraryItem
    }

    private func isFocusDisabled(_ target: PrototypeBrowseFocus) -> Bool {
        #if os(iOS)
        // Directional-entry gates exist for the remote; disabling cells here
        // would silently swallow taps after the toolbar or search had focus.
        return false
        #else
        if railActive { return returnTarget != target }
        return focusPolicy?.allows(target) == false
        #endif
    }

    var body: some View {
        HStack(spacing: PrototypeLayout.columnGap) {
            PrototypeGuideStation(
                channel: channel, section: section,
                favorite: favorite, playing: playing, tune: tune, toggleFavorite: toggleFavorite,
                controls: controls, top: top, height: rowHeight,
                width: PrototypeLayout.stationWidth(for: width),
                focusChanged: { focusChanged(channelFocus, $0) },
                sources: sources, guideTime: programs.isEmpty ? nil : guideTime, hide: hide,
                selectionAction: selectionAction, selectionMarked: selectionMarked,
                libraryItem: currentLibraryItem, openLibraryItem: openLibraryItem,
                selectForPreview: selectForPreview
            )
                .frame(width: PrototypeLayout.stationWidth(for: width))
                .focused(focus, equals: channelFocus)
                .prototypeFocusGate(isFocusDisabled(channelFocus))
            if programs.isEmpty {
                channelContent(
                    width: timelineWidth,
                    elapsedWidth: timelineWidth * now.timeIntervalSince(start) / viewportSeconds,
                    followsTimeline: true
                )
                    .frame(maxWidth: .infinity)
            } else {
                PrototypeSynchronizedTimeline(
                    timeline: timeline,
                    isFocusedRow: focus.wrappedValue?.rowID == channelFocus.rowID,
                    viewportWidth: timelineWidth,
                    maximumOffset: PrototypeLayout.maximumTimelineOffset(for: width, span: span),
                    horizontalNavigation: horizontalNavigation
                ) {
                    // Only programmes near the viewport are built. A lazy stack
                    // can't be used: focus can't move to cells it hasn't made.
                    HStack(spacing: 0) {
                        ForEach(timelineItems) { item in
                            if let slot = item.slot {
                                if let program = slot.program {
                                    Button { activate(program) } label: {
                                        PrototypeProgramLabel(
                                            program: program, now: now,
                                            availableWidth: max(0, cellWidth(slot) - PrototypeLayout.rowInset * 2)
                                        )
                                        .padding(.horizontal, min(PrototypeLayout.rowInset, slotWidth(slot) / 4))
                                        .frame(
                                            width: cellWidth(slot),
                                            height: PrototypeLayout.programHeight(in: rowHeight),
                                            alignment: .leading
                                        )
                                        .clipped()
                                        .background {
                                            PrototypeElapsedProgramFill(
                                                elapsedWidth: timelineWidth * now.timeIntervalSince(slot.start) / viewportSeconds
                                            )
                                        }
                                    }
                                    .buttonStyle(PrototypeGuideButtonStyle(
                                        selected: selectedTarget == programFocus(program.id),
                                        surface: .program,
                                        focusChanged: { focusChanged(programFocus(program.id), $0) }
                                    ))
                                    #if os(tvOS)
                                    .frame(width: cellWidth(slot), height: rowHeight)
                                    .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.programRadius, style: .continuous))
                                    #endif
                                    .padding(.vertical, PrototypeLayout.programInset)
                                    .padding(.trailing, min(PrototypeLayout.cellGap, slotWidth(slot) / 4))
                                    .frame(width: slotWidth(slot), height: rowHeight)
                                    .clipped()
                                    .focused(focus, equals: programFocus(program.id))
                                    .zIndex(focus.wrappedValue == programFocus(program.id) ? 1 : 0)
                                    .prototypeFocusGate(isFocusDisabled(programFocus(program.id)))
                                    .contextMenu {
                                        if let replay, channel.canReplay(program, at: now) {
                                            if program.end <= now {
                                                Button("Replay", systemImage: "play") { replay(program) }
                                            } else {
                                                Button("Watch from Start", systemImage: "backward.end") { replay(program) }
                                            }
                                        }
                                        Button("Program details", systemImage: "info.circle") { details(program) }
                                        PrototypeChannelActions(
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
                                        .padding(.trailing, min(PrototypeLayout.cellGap, slotWidth(slot) / 4))
                                        .frame(width: slotWidth(slot), height: rowHeight)
                                        .clipped()
                                }
                            } else {
                                Color.clear.frame(width: item.width, height: rowHeight)
                            }
                        }
                    }
                    .frame(width: PrototypeLayout.timelineContentWidth(for: width, span: span), height: rowHeight)
                }
                .frame(width: timelineWidth, height: rowHeight)
            }
        }
        .frame(height: rowHeight)
    }

    private var channelFocus: PrototypeBrowseFocus {
        .channel(channel.id, section: section)
    }

    private struct TimelineItem: Identifiable {
        let id: String
        let slot: LiveTVGuideSlot?
        let width: CGFloat
    }

    /// The row's slots within a screen either side of the visible one, with
    /// the rest collapsed into spacers. The window moves a screen at a time,
    /// so scrolling rebuilds rows only when it crosses into the next screen.
    private var timelineItems: [TimelineItem] {
        let slots = LiveTVGuideTimeline.slots(programs: programs, from: start, to: start.addingTimeInterval(span))
        guard timeline.pageWidth > 0 else {
            return slots.map { TimelineItem(id: $0.id, slot: $0, width: slotWidth($0)) }
        }
        let windowStart = start.addingTimeInterval(Double(timeline.page - 1) * viewportSeconds)
        var windowEnd = start.addingTimeInterval(Double(timeline.page + 3) * viewportSeconds)
        #if os(tvOS)
        if timeline.atLeadingEdge, !railActive, focusPolicy?.usesNativeNavigation == false {
            // Vertical browsing stays at Now. Keep one offscreen candidate
            // for the first horizontal move, not two extra screens of menus.
            // Spatial navigation, VoiceOver and focus handoffs keep their window.
            let visibleEnd = start.addingTimeInterval(viewportSeconds)
            windowEnd = slots.first(where: { $0.start >= visibleEnd })?.end ?? visibleEnd
        }
        #endif
        var items: [TimelineItem] = []
        var skipped: CGFloat = 0
        for slot in slots {
            let nearby = slot.end > windowStart && slot.start < windowEnd
            // The current programme is where vertical moves and restoration land.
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

    private func programFocus(_ id: String) -> PrototypeBrowseFocus {
        .program(channelID: channel.id, programID: id, section: section)
    }

    private func channelContent(
        slotID: String? = nil, width: CGFloat, elapsedWidth: CGFloat = 0, followsTimeline: Bool = false
    ) -> some View {
        let target = PrototypeBrowseFocus.channelContent(channel.id, slotID: slotID, section: section)
        return Button {
            #if os(iOS)
            focusChanged(target, true)
            if selectionAction != nil { tune() }
            else { selectForPreview?() }
            #else
            tune()
            #endif
        } label: {
            // Fill the proposed button bounds. Freezing a second copy of the
            // timeline width inside the native label centers it at the *new*
            // width while its station is still moving.
            Color.clear.frame(height: rowHeight).overlay(alignment: .leading) {
                PrototypeGuideGap(channelName: channel.name, height: rowHeight)
                    #if os(iOS)
                    .frame(width: width)
                    #endif
                    .background {
                        if followsTimeline {
                            PrototypeTimelineReader(timeline: timeline) {
                                PrototypeElapsedProgramFill(elapsedWidth: elapsedWidth - $0)
                            }
                        } else {
                            PrototypeElapsedProgramFill(elapsedWidth: elapsedWidth)
                        }
                    }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PrototypeGuideButtonStyle(
            selected: selectedTarget == target,
            surface: .guide, focusChanged: { focusChanged(target, $0) }
        ))
        #if os(tvOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.rowRadius, style: .continuous))
        #endif
        .focused(focus, equals: target)
        .zIndex(focus.wrappedValue == target ? 1 : 0)
        .prototypeFocusGate(isFocusDisabled(target))
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(guideGapState.flatMap {
            $0 == .loading || $0 == .unrequested || $0 == .failed ? nil : Text($0.title)
        } ?? Text(verbatim: ""))
        .accessibilityHint(Text(selectionAction ?? "Play channel"))
        .accessibilityAddTraits(selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-content-\(section.rawValue)-\(channel.number)-\(slotID ?? "whole")")
        .contextMenu {
            PrototypeChannelActions(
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
        slotWidth(slot) - min(PrototypeLayout.cellGap, slotWidth(slot) / 4)
    }

    private var timelineWidth: CGFloat {
        PrototypeLayout.timelineWidth(for: width)
    }

    /// Touch selects the info bar and starts the channel's inline preview.
    /// Explicit Watch and the remote's Select still open fullscreen.
    private func activate(_ program: LiveTVPrototypeProgram) {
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

    private func open(_ program: LiveTVPrototypeProgram) {
        if selectionAction != nil || (program.start <= now && now < program.end) { tune() }
        else { details(program) }
    }
}

struct PrototypeGuideStation: View {
    let channel: LiveTVPrototypeChannel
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
                        PrototypeChannelActions(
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
        .modifier(PrototypeGuideStationStyle(focusChanged: focusChanged))
        #if os(tvOS)
        .menuStyle(.button)
        .frame(width: width ?? PrototypeLayout.stationColumnWidth, height: height ?? PrototypeLayout.rowHeight)
        .clipShape(RoundedRectangle(cornerRadius: PrototypeLayout.rowRadius, style: .continuous))
        #endif
        .accessibilityLabel(Text(channel.name))
        .accessibilityValue(Text("Channel \(channel.number)"))
        .accessibilityHint(Text(selectionAction ?? (selectForPreview == nil ? "Channel actions" : "Play channel")))
        .accessibilityAddTraits(playing || selectionMarked ? .isSelected : [])
        .accessibilityIdentifier("live-tv-channel-\(section.rawValue)-\(channel.number)")
    }

    private var channelActions: some View {
        Group {
            PrototypeChannelActions(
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
            PrototypeNativeGuideLabel(content: stationMark, surface: .station, focusChanged: focusChanged)
        } else {
            stationMark
        }
        #else
        stationMark
        #endif
    }

    private var stationMark: some View {
        PrototypeStationMark(
            channel: channel,
            plateSize: CGSize(
                width: width ?? PrototypeLayout.stationColumnWidth, height: height ?? PrototypeLayout.rowHeight
            ),
            cornerRadius: PrototypeLayout.rowRadius,
            contentInset: PrototypeLayout.guideStationArtworkInset,
            horizontalContentInset: PrototypeLayout.guideStationHorizontalArtworkInset,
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

private struct PrototypeChannelActions: View {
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

struct PrototypeProgramLabel: View {
    let program: LiveTVPrototypeProgram
    let now: Date
    var availableWidth: CGFloat? = nil
    @ScaledMetric(relativeTo: .subheadline) private var minimumTitleWidth: CGFloat = 44
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize

    var body: some View {
        VStack(alignment: .leading, spacing: PrototypeLayout.smallGap) {
            if let availableWidth, availableWidth < minimumTitleWidth {
                Image(systemName: "ellipsis").font(.caption)
            } else {
                Text(program.title).font(.system(size: fontSize, weight: .regular))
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

struct PrototypeGuideGap: View {
    let channelName: String
    let height: CGFloat
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var fontSize = PrototypeLayout.guideFontSize
    var body: some View {
        Text(channelName)
            .font(.system(size: fontSize))
            #if os(tvOS)
            .foregroundStyle(.primary)
            #else
            .foregroundStyle(palette.primaryText.opacity(0.8))
            #endif
            .lineLimit(2)
            .padding(.horizontal, PrototypeLayout.rowInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .accessibilityHint("No program listing for this time.")
    }
}

/// The guide's live horizontal position. Rows and the ruler observe it
/// directly, so a scroll frame reaches only them instead of re-rendering the
/// whole guide; the owner's binding is committed once scrolling settles.
@MainActor
@Observable
final class PrototypeTimelineScroll {
    var offset: CGFloat { didSet { updatePage() } }
    /// Which screen-width of the timeline the leading edge is on. Rows build
    /// their cells around it, so they rebuild per screen rather than per frame.
    private(set) var page = 0
    private(set) var atLeadingEdge = true
    /// The visible timeline's width; zero builds every cell.
    @ObservationIgnored var pageWidth: CGFloat = 0 { didSet { updatePage() } }
    /// Programme time one page spans.
    @ObservationIgnored var pageSeconds: TimeInterval = 0 { didSet { updatePage() } }
    /// Which six-hour block the leading edge is in; guide listings load around it.
    private(set) var block = 0
    @ObservationIgnored var settled: ((CGFloat) -> Void)?
    /// Called on every scroll a row makes, while it is still moving.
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
        let nextBlock = Int(seconds / PrototypeLayout.timelineSpanSeconds)
        if nextBlock != block { block = nextBlock }
    }

    /// Records a scroll made in a row and commits it after the movement stops.
    func scrolled(to value: CGFloat) {
        offset = value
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
    }
}

/// Reads the live offset in its own view, keeping the dependency out of the
/// caller's body.
struct PrototypeTimelineReader<Content: View>: View {
    let timeline: PrototypeTimelineScroll
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View { content(timeline.offset) }
}

/// Each virtualized row keeps its station outside the horizontal scroller.
/// Only the focused/dragged row publishes movement; followers never feed back.
/// Per-frame values stay out of this view's body so scrolling never rebuilds
/// the row's programmes.
private struct PrototypeSynchronizedTimeline<Content: View>: View {
    let timeline: PrototypeTimelineScroll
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
        .modifier(PrototypeTimelineEdgeFade(timeline: timeline, maximumOffset: maximumOffset))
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
        .modifier(PrototypeTimelineFollower(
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

private struct PrototypeTimelineFollower: ViewModifier {
    let timeline: PrototypeTimelineScroll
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

private struct PrototypeTimelineEdgeFade: ViewModifier {
    let timeline: PrototypeTimelineScroll
    let maximumOffset: CGFloat

    func body(content: Content) -> some View {
        let fade = PrototypeScrollFade(
            before: timeline.offset, after: maximumOffset - timeline.offset,
            distance: PrototypeLayout.horizontalFade
        )
        content.horizontalEdgeFadeMask(
            fadeWidth: PrototypeLayout.horizontalFade,
            leadingStrength: fade.leading,
            trailingStrength: fade.trailing
        )
    }
}
