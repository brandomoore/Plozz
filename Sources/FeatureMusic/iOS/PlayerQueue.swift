// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import AVKit
import UIKit
#endif

// MARK: - AirPlay route picker

#if canImport(UIKit)
struct AirPlayRoutePicker: UIViewRepresentable {
    var tint: UIColor = .label

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = tint
        v.activeTintColor = tint
        v.prioritizesVideoDevices = false
        v.backgroundColor = .clear
        return v
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AVRoutePickerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: uiView.intrinsicContentSize)
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {
        view.tintColor = tint
        view.activeTintColor = tint
    }
}

@MainActor
final class AudioRouteMonitor: ObservableObject {
    struct Output: Equatable {
        var name: String
        var icon: String
        var showsLabel: Bool
        var showsSourcePrefix: Bool
    }

    @Published private(set) var output: Output

    private var observer: NSObjectProtocol?

    init() {
        output = Self.current()
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.output = Self.current() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private static func current() -> Output {
        let route = AVAudioSession.sharedInstance().currentRoute
        guard let out = route.outputs.first else {
            return Output(name: "iPhone", icon: airPlaySymbol, showsLabel: false, showsSourcePrefix: false)
        }
        return classify(port: out.portType, name: out.portName)
    }

    private static func classify(port: AVAudioSession.Port, name: String) -> Output {
        switch port {
        case .builtInSpeaker, .builtInReceiver:
            return Output(name: "iPhone", icon: airPlaySymbol, showsLabel: false, showsSourcePrefix: false)
        case .headphones, .headsetMic:
            return Output(name: name, icon: "headphones", showsLabel: true, showsSourcePrefix: false)
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return Output(name: name, icon: bluetoothIcon(name: name),
                          showsLabel: true, showsSourcePrefix: false)
        case .usbAudio:
            return Output(name: name, icon: "headphones", showsLabel: true, showsSourcePrefix: false)
        case .airPlay:
            // The public AirPlay route API doesn't reliably identify the receiving
            // device, so a device-specific glyph can be wrong.
            return Output(name: name, icon: airPlaySymbol,
                          showsLabel: true, showsSourcePrefix: true)
        case .carAudio:
            return Output(name: name, icon: "car.fill", showsLabel: true, showsSourcePrefix: true)
        case .HDMI, .displayPort:
            return Output(name: name, icon: "tv.fill", showsLabel: true, showsSourcePrefix: true)
        default:
            return Output(name: name, icon: airPlaySymbol, showsLabel: true, showsSourcePrefix: true)
        }
    }

    private static func bluetoothIcon(name: String) -> String {
        let n = name.lowercased()
        if n.contains("airpod") { return airPodsIcon(name: n) }
        return "headphones"
    }

    private static func airPodsIcon(name n: String) -> String { // l10n:content — device-name matching returns an SF Symbol identifier
        if n.contains("max") {
            return firstAvailableSymbol(["airpods.max", "airpodsmax", "airpods"])
        }
        if n.contains("pro") {
            return firstAvailableSymbol(["airpods.pro", "airpodspro", "airpods"])
        }
        if n.contains("gen 4") || n.contains("gen4") || n.contains("4th gen") || n.contains("generation 4") {
            return firstAvailableSymbol(["airpods.gen4", "airpods.gen3", "airpods"])
        }
        if n.contains("gen 3") || n.contains("gen3") || n.contains("3rd gen") || n.contains("generation 3") {
            return firstAvailableSymbol(["airpods.gen3", "airpods"])
        }
        return "airpods"
    }

    private static func firstAvailableSymbol(_ candidates: [String]) -> String {
        for name in candidates where UIImage(systemName: name) != nil { return name }
        return candidates.last ?? "airpods"
    }

    private static var airPlaySymbol: String {
        firstAvailableSymbol(["airplayaudio", "airplay.audio"])
    }
}
#endif

// MARK: - Queue panel

struct HistoryHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct HistoryHeaderHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct QueueCardHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct QueueControlsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct QueueRowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct QueueReorderIdentity: Equatable {
    let track: Track
    let occurrence: Int
}

struct PlayerQueuePanel<Card: View, Controls: View>: View {
    var playback: MusicPlayerAdapter
    var queueP: CGFloat
    var bodyP: CGFloat
    var bodyRise: CGFloat = 0
    var bodyOpacity: Double = 1
    var resetToken: Int
    var onSelect: (Int) -> Void
    var onClearHistory: () -> Void
    var onClearQueue: () -> Void
    var onReorderActive: (Bool) -> Void = { _ in }
    var onCommitReorder: (Int, Int) -> Void = { _, _ in }
    var reorderExtraHeight: CGFloat = 0
    var onPull: (CGFloat) -> Void = { _ in }
    var onPullEnd: (CGFloat, CGFloat) -> Void = { _, _ in }
    @ViewBuilder var card: () -> Card
    @ViewBuilder var queueControls: () -> Controls
    /// When the player occupies a separate column, no card reports a height and the sticky
    /// controls must not wait for one.
    var showsNowPlayingCard: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var historyHeight: CGFloat = 0
    @State private var viewportH: CGFloat = 0
    @State private var scrollY: CGFloat = 0
    @State private var historyHeaderH: CGFloat = 0
    @State private var cardHeight: CGFloat = 0
    @State private var queueControlsH: CGFloat = 0
    @State private var upNextRowH: CGFloat = 0
    @State private var dragFrom: Int? = nil
    /// A track can appear in the queue more than once, so its ID alone doesn't identify the
    /// dragged row.
    @State private var draggedQueueItem: QueueReorderIdentity?
    @State private var reorderItemsAtPickup: [Track] = []
    /// Keep a cancelled drag invalid until lift. After playback advances, the next drag update
    /// can pick up a different track at the same offset.
    @State private var reorderInvalidated = false
    @GestureState private var reorderGestureActive = false
    @State private var dragTo: Int? = nil
    @State private var dragOffset: CGFloat = 0
    @State private var reorderGrown = false
    @State private var reorderPan: CGFloat = 0
    @State private var reorderTranslation: CGFloat = 0
    @State private var reorderFingerY: CGFloat = 0
    @State private var reorderScrollBase: CGFloat = 0
    @State private var reorderScrollRequest: QueueScrollRequest?
    @State private var reorderScrollRequestID = 0
    @State private var reorderGeneration = 0
    @State private var autoScroller = QueueAutoScroller()

    private let nowPlayingID = "queue.nowPlaying"

    private var usesStickyHeaders: Bool {
#if os(iOS)
        if #available(iOS 18.0, *) { return true } else { return false }
#else
        return false
#endif
    }

    private var detentTop: CGFloat { max(0, historyHeight) }

    private var activeReorderExtraHeight: CGFloat {
        reorderGrown ? reorderExtraHeight : 0
    }

    var body: some View {
        GeometryReader { geo in
            let baseH = geo.size.height
            let grownH = baseH + activeReorderExtraHeight
            Group {
#if os(iOS)
                if #available(iOS 18.0, *) {
                    scrollBase
                        .modifier(QueueManualSnap18(detentTop: detentTop,
                                                    viewportH: viewportH,
                                                    enabled: !reduceMotion,
                                                    resetToken: resetToken,
                                                    externalScrollRequest: reorderScrollRequest,
                                                    onExternalScrollApplied: { y in
                                                        scrollY = y
                                                        reorderPan = 0
                                                    },
                                                    onScrollY: { scrollY = $0 }))
                } else {
                    ScrollViewReader { proxy in
                        scrollBase
                            .modifier(QueueSnapModifier(detentTop: detentTop,
                                                        enabled: !reduceMotion))
                            .onAppear { resetToCard(proxy) }
                            .onChange(of: resetToken) { _, _ in resetToCard(proxy) }
                    }
                }
#else
                ScrollViewReader { proxy in
                    scrollBase
                        .modifier(QueueSnapModifier(detentTop: detentTop,
                                                    enabled: !reduceMotion))
                        .onAppear { resetToCard(proxy) }
                        .onChange(of: resetToken) { _, _ in resetToCard(proxy) }
                }
#endif
            }
            .frame(height: grownH, alignment: .top)
            .coordinateSpace(.named("queueReorderSpace"))
            .opacity(queueP)
            .mask(bottomFadeMask)
            .overlay(alignment: .top) { pinnedHistoryHeader.opacity(bodyOpacity) }
            .overlay(alignment: .top) { pinnedQueueControls.opacity(bodyOpacity) }
            .clipped()
            .modifier(QueuePullGestureModifier(atTop: scrollY <= 0.5,
                                               enabled: dragFrom == nil,
                                               onPull: onPull,
                                               onEnd: onPullEnd))
            .onPreferenceChange(HistoryHeightKey.self) { historyHeight = $0 }
            .onPreferenceChange(HistoryHeaderHeightKey.self) { historyHeaderH = $0 }
            .onPreferenceChange(QueueCardHeightKey.self) { cardHeight = $0 }
            .onPreferenceChange(QueueControlsHeightKey.self) { queueControlsH = $0 }
            .onPreferenceChange(QueueRowHeightKey.self) { if $0 > 0 { upNextRowH = $0 } }
            .onAppear { viewportH = baseH }
            .onDisappear { cancelReorder() }
            .onChange(of: geo.size.height) { _, h in viewportH = h }
            .onChange(of: playback.queueRevision) { _, _ in
                guard dragFrom != nil else { return }
                cancelReorder()
            }
            .onChange(of: reorderGestureActive) { _, active in
                if !active { reorderInvalidated = false }
            }
        }
    }

    @ViewBuilder private var pinnedHistoryHeader: some View {
        if usesStickyHeaders, detentTop > 1, !playback.history.isEmpty,
           historyHeaderH > 0 {
            historyHeaderRow
                .padding(.horizontal, 24)
                .padding(.top, 2)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: pinnedHeaderY)
                .opacity(queueP)
        }
    }

    private var pinnedHeaderY: CGFloat {
        let y = scrollY
        let pushedByCard = detentTop - y - historyHeaderH
        return min(max(-y, 0), pushedByCard)
    }

    @ViewBuilder private var pinnedQueueControls: some View {
        if usesStickyHeaders, !showsNowPlayingCard || cardHeight > 0, queueControlsH > 0 {
            queueControlsBlock
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .offset(y: queueControlsY)
                .modifier(BodyRise(progress: bodyP, start: bodyRiseStart, distance: bodyRise, ease: bodyRiseEase))
                .modifier(BodyFade(progress: bodyP, start: bodyFadeStart))
        }
    }

    private var queueControlsY: CGFloat {
        max(0, detentTop + cardHeight - effScrollY)
    }

    /// Native rubber-banding makes the offset negative. Clamping it to zero leaves the pinned
    /// overlays behind as the rows move down.
    private var effScrollY: CGFloat { scrollY + reorderPan }

    private let bodyRiseStart: CGFloat = 0.45

    private let bodyRiseEase: CGFloat = 2

    private let bodyFadeStart: CGFloat = 0.6

    private var topFadeAmount: CGFloat {
        let historyFade = max(0, min(historyHeaderH, historyHeaderH + pinnedHeaderY))
        let queueFade = max(0, min(queueControlsH, effScrollY - detentTop))
        return max(historyFade, queueFade)
    }

    private var scrollBase: some View {
        ScrollView {
            // History starts offscreen above the card. Lazy layout can report zero
            // height there and disable snapping.
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    history
                }
                .background(GeometryReader { g in
                    Color.clear.preference(key: HistoryHeightKey.self,
                                           value: g.size.height)
                })
                .opacity(bodyOpacity)
                card()
                    .id(nowPlayingID)
                    .background(GeometryReader { g in
                        Color.clear.preference(key: QueueCardHeightKey.self,
                                               value: g.size.height)
                    })
                queueControlsBlock
                    .opacity(usesStickyHeaders ? 0 : 1)
                    .allowsHitTesting(!usesStickyHeaders)
                    .modifier(BodyRise(progress: bodyP, start: bodyRiseStart, distance: bodyRise, ease: bodyRiseEase))
                    .modifier(BodyFade(progress: bodyP, start: bodyFadeStart))
                    .background(GeometryReader { g in
                        Color.clear.preference(key: QueueControlsHeightKey.self,
                                               value: g.size.height)
                    })
                    .opacity(bodyOpacity)
                upNextRows
                    .modifier(BodyRise(progress: bodyP, start: bodyRiseStart, distance: bodyRise, ease: bodyRiseEase))
                    .modifier(BodyFade(progress: bodyP, start: bodyFadeStart))
                    .opacity(bodyOpacity)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            // Add the padding outside the minimum height so content grows as much as
            // the viewport for every queue length, or SwiftUI can clamp away the scroll
            // position.
            .frame(minHeight: detentTop + viewportH, alignment: .top)
            .padding(.bottom, activeReorderExtraHeight)
            .offset(y: -reorderPan)
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(dragFrom != nil)
    }

    /// On iOS 17, scrollTo in onAppear can silently do nothing until the scroll view has its
    /// content size.
    private func resetToCard(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo(nowPlayingID, anchor: .top)
        }
    }
    private var bottomFadeMask: some View {
        let clearH = topFadeAmount
        let tail = min(16, clearH)
        return VStack(spacing: 0) {
            if clearH > 0.5 {
                Color.clear.frame(height: clearH)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: tail)
            }
            Rectangle().fill(Color.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 40)
        }
    }

    // MARK: History

    private static var historyLimit: Int { 200 }

    @ViewBuilder private var history: some View {
        let items = playback.history
        if !items.isEmpty {
            let first = max(0, items.count - Self.historyLimit)
            historyHeaderRow
                .padding(.top, 2)
                .padding(.bottom, 8)
                .opacity(usesStickyHeaders ? 0 : 1)
                .allowsHitTesting(!usesStickyHeaders)
                .background(GeometryReader { g in
                    Color.clear.preference(key: HistoryHeaderHeightKey.self,
                                           value: g.size.height)
                })

            ForEach(first..<items.count, id: \.self) { index in
                row(track: items[index], orderPosition: index, dimmed: true)
            }
            .padding(.bottom, 4)
        }
    }

    private var historyHeaderRow: some View {
        HStack {
            Text("History").font(.headline)
            Spacer()
            Button("Clear", action: onClearHistory)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Queue controls + up-next

    private var queueControlsBlock: some View {
        VStack(alignment: .leading, spacing: 12) {
            queueControls()
            if !playback.upNext.isEmpty {
                queueHeaderRow
            }
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private var queueHeaderRow: some View {
        HStack {
            Text("Queue").font(.headline)
            Spacer()
            Button("Clear", action: onClearQueue)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    /// A library shuffle can trigger thousands of artwork loads before the panel opens if these
    /// rows are eager. Only History needs a complete height for snapping.
    @ViewBuilder private var upNextRows: some View {
        let items = playback.upNext
        if items.isEmpty {
            Text("Nothing in the queue")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
        } else {
            let base = playback.history.count + 1
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(items.indices, id: \.self) { index in
                    let track = items[index]
                    row(track: track, orderPosition: base + index,
                        showsHandle: true, upNextIndex: index)
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(.white.opacity(dragFrom == index ? 0.14 : 0))
                                .padding(.horizontal, -6)
                        }
                        .shadow(color: .black.opacity(dragFrom == index ? 0.3 : 0),
                                radius: 14, y: 6)
                        .offset(y: reorderOffset(index))
                        .zIndex(dragFrom == index ? 1 : 0)
                }
            }
        }
    }

    // MARK: Row

    private func row(track: Track, orderPosition: Int,
                     dimmed: Bool = false, showsHandle: Bool = false,
                     upNextIndex: Int? = nil) -> some View {
        HStack(spacing: 12) {
            Button {
                onSelect(orderPosition)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(track: track,
                                seed: track.albumTitle ?? track.title,
                                size: 44, cornerRadius: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .lineLimit(1)
                        Text(track.artistName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
                .opacity(dimmed ? 0.6 : 1)
            }
            .buttonStyle(.plain)
            .accessibilityActions {
                if let upNextIndex, upNextIndex > 0 {
                    Button("Move Up") {
                        accessibilityMoveUpNext(from: upNextIndex, by: -1)
                    }
                }
                if let upNextIndex, upNextIndex < playback.upNext.count - 1 {
                    Button("Move Down") {
                        accessibilityMoveUpNext(from: upNextIndex, by: 1)
                    }
                }
            }

            if showsHandle {
                reorderHandle(upNextIndex: upNextIndex)
            }
        }
        .padding(.vertical, 6)
        .background(
            Group {
                if showsHandle {
                    GeometryReader { g in
                        Color.clear.preference(key: QueueRowHeightKey.self,
                                               value: g.size.height)
                    }
                }
            }
        )
    }

    private let reorderLiftSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    private let reorderPartSpring = Animation.spring(response: 0.30, dampingFraction: 0.82)
    private let reorderGrowSpring = Animation.spring(response: 0.34, dampingFraction: 0.9)
    private let reorderEdgeZone: CGFloat = 84
    private let reorderMaxScrollSpeed: CGFloat = 420
    private let reorderChromeReturnDelay: TimeInterval = 0.5

    private func reorderIdentity(at index: Int, in items: [Track]) -> QueueReorderIdentity {
        let track = items[index]
        let occurrence = items[..<index].reduce(into: 0) { count, candidate in
            if candidate == track { count += 1 }
        }
        return QueueReorderIdentity(track: track, occurrence: occurrence)
    }

    private func index(of identity: QueueReorderIdentity, in items: [Track]) -> Int? {
        var occurrence = 0
        for (index, track) in items.enumerated() where track == identity.track {
            if occurrence == identity.occurrence { return index }
            occurrence += 1
        }
        return nil
    }

    @discardableResult
    private func commitValidatedReorder(from: Int, to: Int,
                                        identity: QueueReorderIdentity,
                                        expectedItems: [Track]) -> Bool {
        let currentItems = playback.upNext
        guard currentItems == expectedItems,
              currentItems.indices.contains(to),
              index(of: identity, in: currentItems) == from else { return false }
        if from != to { onCommitReorder(from, to) }
        return true
    }

    private func accessibilityMoveUpNext(from: Int, by distance: Int) {
        let items = playback.upNext
        let to = from + distance
        guard items.indices.contains(from), items.indices.contains(to) else { return }
        let identity = reorderIdentity(at: from, in: items)
        if commitValidatedReorder(from: from, to: to,
                                  identity: identity, expectedItems: items) {
            reorderMoveHaptic()
        }
    }

    private func cancelReorder() {
        guard dragFrom != nil || reorderGrown else { return }
        reorderGeneration &+= 1
        reorderInvalidated = true
        autoScroller.stop()
        autoScroller.onTick = nil
        draggedQueueItem = nil
        reorderItemsAtPickup = []
        reorderScrollRequest = nil
        withAnimation(reorderGrowSpring) {
            dragFrom = nil
            dragTo = nil
            dragOffset = 0
            reorderTranslation = 0
            reorderFingerY = 0
            reorderPan = 0
            reorderGrown = false
        }
        onReorderActive(false)
    }

    private func reorderOffset(_ i: Int) -> CGFloat {
        guard let from = dragFrom else { return 0 }
        if i == from { return dragOffset }
        guard let to = dragTo, from != to, upNextRowH > 0 else { return 0 }
        if from < to, i > from, i <= to { return -upNextRowH }
        if to < from, i >= to, i < from { return upNextRowH }
        return 0
    }

    @ViewBuilder
    private func reorderHandle(upNextIndex: Int?) -> some View {
        Image(mozz: "line.3.horizontal")
            .font(.body)
            .foregroundStyle(.tertiary)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .named("queueReorderSpace"))
                    .updating($reorderGestureActive) { _, active, _ in
                        active = true
                    }
                    .onChanged { value in
                        guard let idx = upNextIndex else { return }
                        guard !reorderInvalidated else { return }
                        if dragFrom == nil {
                            let items = playback.upNext
                            guard items.indices.contains(idx) else { return }
                            reorderGeneration &+= 1
                            draggedQueueItem = reorderIdentity(at: idx, in: items)
                            reorderItemsAtPickup = items
                            reorderScrollBase = scrollY
                            reorderPan = 0
                            reorderTranslation = 0
                            onReorderActive(true)
                            reorderPickupHaptic()
                            withAnimation(reorderGrowSpring) { reorderGrown = true }
                            withAnimation(reorderLiftSpring) {
                                dragFrom = idx
                                dragTo = idx
                            }
                            autoScroller.onTick = { deltaTime in
                                stepAutoScroll(deltaTime: deltaTime)
                            }
                            autoScroller.start()
                        }
                        reorderTranslation = value.translation.height
                        reorderFingerY = value.location.y
                        updateReorderFollow()
                    }
                    .onEnded { _ in
                        autoScroller.stop()
                        autoScroller.onTick = nil
                        reorderInvalidated = false
                        guard let from = dragFrom else { return }
                        let to = dragTo ?? from
                        guard let draggedQueueItem,
                              commitValidatedReorder(from: from, to: to,
                                                     identity: draggedQueueItem,
                                                     expectedItems: reorderItemsAtPickup) else {
                            cancelReorder()
                            return
                        }
                        let closeGeneration = reorderGeneration
                        reorderDropHaptic()
                        let transfersReorderPan: Bool
#if os(iOS)
                        if #available(iOS 18.0, *), abs(reorderPan) > 0.5 {
                            transfersReorderPan = true
                            reorderScrollRequestID &+= 1
                            reorderScrollRequest = QueueScrollRequest(
                                id: reorderScrollRequestID,
                                y: reorderScrollBase + reorderPan
                            )
                        } else {
                            transfersReorderPan = false
                        }
#else
                        transfersReorderPan = false
#endif
                        dragFrom = nil
                        dragTo = nil
                        dragOffset = 0
                        reorderTranslation = 0
                        self.draggedQueueItem = nil
                        reorderItemsAtPickup = []
                        DispatchQueue.main.asyncAfter(deadline: .now() + reorderChromeReturnDelay) {
                            guard dragFrom == nil,
                                  reorderGeneration == closeGeneration else { return }
                            withAnimation(reorderGrowSpring) {
                                reorderGrown = false
                                if !transfersReorderPan { reorderPan = 0 }
                            }
                            onReorderActive(false)
                        }
                    }
            )
    }

    private func updateReorderFollow() {
        guard let idx = dragFrom, upNextRowH > 0 else {
            dragOffset = reorderTranslation
            return
        }
        let count = playback.upNext.count
        let lo = CGFloat(-idx) * upNextRowH
        let hi = CGFloat(count - 1 - idx) * upNextRowH
        let displacement = min(max(reorderTranslation + reorderPan, lo), hi)
        dragOffset = displacement
        let steps = Int((displacement / upNextRowH).rounded())
        let target = min(max(idx + steps, 0), max(0, count - 1))
        if target != dragTo {
            withAnimation(reorderPartSpring) { dragTo = target }
            reorderMoveHaptic()
        }
    }

    private func stepAutoScroll(deltaTime: TimeInterval) {
        guard dragFrom != nil, upNextRowH > 0 else { return }
        let grownH = viewportH + activeReorderExtraHeight
        let y = reorderFingerY
        var delta: CGFloat = 0
        if y < reorderEdgeZone {
            let depth = (reorderEdgeZone - max(0, y)) / reorderEdgeZone
            delta = -reorderMaxScrollSpeed * smoothEdgeDepth(depth) * CGFloat(deltaTime)
        } else if y > grownH - reorderEdgeZone {
            let depth = (max(0, y) - (grownH - reorderEdgeZone)) / reorderEdgeZone
            delta = reorderMaxScrollSpeed * smoothEdgeDepth(depth) * CGFloat(deltaTime)
        }
        guard delta != 0 else { return }
        let count = playback.upNext.count
        // Include the pickup offset in both bounds so a drag starting above the detent or
        // beyond the estimated bottom doesn't jump on the first tick.
        let contentBottom = detentTop + cardHeight + queueControlsH
            + CGFloat(count) * upNextRowH + 24
        let minEff = min(reorderScrollBase, detentTop)
        let maxEff = max(reorderScrollBase, max(minEff, contentBottom - grownH))
        let eff = reorderScrollBase + reorderPan
        let newEff = min(max(eff + delta, minEff), maxEff)
        guard newEff != eff else { return }
        reorderPan = newEff - reorderScrollBase
        updateReorderFollow()
    }

    private func smoothEdgeDepth(_ raw: CGFloat) -> CGFloat {
        let t = min(1, max(0, raw))
        return t * t * (3 - 2 * t)
    }

    #if canImport(UIKit)
    private func reorderPickupHaptic() {
        let g = UIImpactFeedbackGenerator(style: .medium); g.prepare(); g.impactOccurred()
    }
    private func reorderMoveHaptic() { UISelectionFeedbackGenerator().selectionChanged() }
    private func reorderDropHaptic() {
        let g = UIImpactFeedbackGenerator(style: .rigid); g.prepare(); g.impactOccurred()
    }
    #else
    private func reorderPickupHaptic() {}
    private func reorderMoveHaptic() {}
    private func reorderDropHaptic() {}
    #endif
}

#if canImport(UIKit)
private final class QueueAutoScroller {
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private lazy var proxy = QueueAutoScrollDisplayLinkProxy(owner: self)
    var onTick: ((TimeInterval) -> Void)?

    func start() {
        stop()
        let link = CADisplayLink(target: proxy, selector: #selector(proxy.tick(_:)))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let elapsed = lastTimestamp.map { link.timestamp - $0 } ?? link.duration
        lastTimestamp = link.timestamp
        onTick?(min(max(elapsed, 0), 1.0 / 30.0))
    }

    deinit { stop() }
}

private final class QueueAutoScrollDisplayLinkProxy: NSObject {
    weak var owner: QueueAutoScroller?

    init(owner: QueueAutoScroller) {
        self.owner = owner
    }

    @objc func tick(_ link: CADisplayLink) {
        owner?.tick(link)
    }
}
#else
private final class QueueAutoScroller {
    private var timer: Timer?
    private var lastTick: Date?
    var onTick: ((TimeInterval) -> Void)?

    func start() {
        stop()
        lastTick = Date()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            let elapsed = now.timeIntervalSince(lastTick ?? now)
            lastTick = now
            onTick?(min(max(elapsed, 0), 1.0 / 30.0))
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        lastTick = nil
    }

    deinit { stop() }
}
#endif

private struct BodyRise: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var distance: CGFloat
    var ease: CGFloat = 1
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        let t = min(1, max(0, (progress - start) / span))
        let remaining = CGFloat(pow(Double(1 - t), Double(ease)))
        return content.offset(y: remaining * distance)
    }
}

private struct BodyFade: ViewModifier, Animatable {
    var progress: CGFloat
    var start: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let span = max(0.0001, 1 - start)
        let o = min(1, max(0, (progress - start) / span))
        return content.opacity(Double(o))
    }
}

// MARK: - Two-detent "stuck to top" snap scroll

private struct QueueScrollRequest: Equatable {
    let id: Int
    let y: CGFloat
}

#if os(iOS)
@available(iOS 18.0, *)
private struct QueueManualSnap18: ViewModifier {
    var detentTop: CGFloat
    var viewportH: CGFloat
    var enabled: Bool
    var resetToken: Int
    /// Apply the native offset without animation in the same transaction that removes the
    /// visual pan, or the list moves during the handoff.
    var externalScrollRequest: QueueScrollRequest?
    var onExternalScrollApplied: (CGFloat) -> Void
    var onScrollY: (CGFloat) -> Void

    @State private var scrollPos = ScrollPosition()
    @State private var currentY: CGFloat = 0
    @State private var prevY: CGFloat = 0
    @State private var recentDelta: CGFloat = 0
    @State private var isDocked = true
    @State private var hapticArmed = false
    @State private var hasUserScrolled = false
    @State private var programmatic = false
    @State private var sealTick = 0

    private let sealBreakThreshold: CGFloat = 12
    private let reSealThreshold: CGFloat = 3
    private var bottomDetent: CGFloat { max(0, detentTop - viewportH) }

    func body(content: Content) -> some View {
        content
            .scrollPosition($scrollPos)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, y in
                let d = y - prevY
                prevY = y
                recentDelta = recentDelta * 0.4 + d * 0.6
                currentY = y
                onScrollY(y)
                updateSeal(y)
            }
            .onScrollPhaseChange { oldPhase, newPhase, _ in
                if newPhase == .interacting { hasUserScrolled = true }
                if oldPhase == .interacting {
                    snapToNearest()
                }
            }
            .sensoryFeedback(.impact(weight: .heavy, intensity: 1.0), trigger: sealTick)
            .onAppear { pinToTop() }
            .onChange(of: resetToken) { _, _ in
                hasUserScrolled = false
                pinToTop()
            }
            .onChange(of: externalScrollRequest) { _, request in
                guard let request else { return }
                applyExternalScroll(request.y)
            }
            .onChange(of: detentTop) { _, _ in
                if !hasUserScrolled { pinToTop() }
            }
    }

    private func applyExternalScroll(_ y: CGFloat) {
        let target = max(0, y)
        programmatic = true
        hasUserScrolled = true
        recentDelta = 0
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            scrollPos.scrollTo(y: target)
            currentY = target
            prevY = target
            onExternalScrollApplied(target)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            programmatic = false
        }
    }

    private func pinToTop() {
        programmatic = true
        isDocked = true
        hapticArmed = false
        scrollPos.scrollTo(y: detentTop)
        DispatchQueue.main.async { scrollPos.scrollTo(y: detentTop) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            programmatic = false
            hapticArmed = true
        }
    }

    private func snapToNearest() {
        guard enabled, !programmatic else { return }
        let top = detentTop
        let bottom = bottomDetent
        guard top - bottom > 40 else { return }
        let y = currentY
        guard y > bottom - 0.5, y < top + 0.5 else { return }
        let target: CGFloat
        if recentDelta > 2 { target = top }
        else if recentDelta < -2 { target = bottom }
        else { target = (y - bottom) >= (top - bottom) / 2 ? top : bottom }
        guard abs(target - y) > 0.5 else { return }
        programmatic = true
        // UIKit jumps to an animated scroll target during deceleration. Stop momentum at
        // the current offset first, then start the spring on the next turn.
        scrollPos.scrollTo(y: y)
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.9)) {
                scrollPos.scrollTo(y: target)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { programmatic = false }
        }
    }

    private func updateSeal(_ y: CGFloat) {
        let top = detentTop
        let bottom = bottomDetent
        guard top - bottom > 40 else { return }
        let nearest = abs(y - top) <= abs(y - bottom) ? top : bottom
        let dist = abs(y - nearest)
        if isDocked {
            if dist > sealBreakThreshold {
                isDocked = false
                if hapticArmed && !programmatic { sealTick &+= 1 }
            }
        } else if dist < reSealThreshold {
            isDocked = true
        }
    }
}
#endif

// MARK: - Top-of-list pull-to-dismiss (per-gesture, start-position gated)

#if os(iOS)
@available(iOS 18.0, *)
private struct QueuePullGesture: UIGestureRecognizerRepresentable {
    var atTop: Bool
    var enabled: Bool
    var onPull: (CGFloat) -> Void
    /// The arguments are downward distance in points and downward velocity in points per
    /// second.
    var onEnd: (CGFloat, CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        return pan
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.atTop = atTop
        context.coordinator.enabled = enabled
        context.coordinator.onPull = onPull
        context.coordinator.onEnd = onEnd
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.handle(recognizer)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var atTop = true
        var enabled = true
        var onPull: (CGFloat) -> Void = { _ in }
        var onEnd: (CGFloat, CGFloat) -> Void = { _, _ in }
        private var beganAtTop = false
        private var pullCommitted = false
        /// Keep this above the reorder gesture's activation distance so a handle drag can
        /// disarm dismissal before the drawer moves.
        private let pullActivate: CGFloat = 14
        private weak var scrollView: UIScrollView?
        private var didFreezeBounce = false

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if scrollView == nil, let sv = other.view as? UIScrollView { scrollView = sv }
            return true
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { true }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldReceive touch: UITouch) -> Bool { true }

        private func setBounceFrozen(_ frozen: Bool) {
            guard let sv = scrollView else { return }
            if frozen, !didFreezeBounce {
                sv.bounces = false
                didFreezeBounce = true
            } else if !frozen, didFreezeBounce {
                sv.bounces = true
                didFreezeBounce = false
            }
        }

        private func findScrollView(_ v: UIView?) -> UIScrollView? {
            guard let v else { return nil }
            if let sv = v as? UIScrollView { return sv }
            for sub in v.subviews {
                if let found = findScrollView(sub) { return found }
            }
            return nil
        }

        func handle(_ g: UIPanGestureRecognizer) {
            // The gesture's view moves with the drawer, so measuring translation there
            // cancels the finger movement that drives the drag.
            let space = g.view?.window
            let t = g.translation(in: space).y
            switch g.state {
            case .began:
                if scrollView == nil { scrollView = findScrollView(g.view) }
                beganAtTop = atTop && enabled
                pullCommitted = false
                if beganAtTop { setBounceFrozen(true) }
            case .changed:
                guard beganAtTop else { break }
                if !enabled {
                    onPull(0)
                    beganAtTop = false
                    pullCommitted = false
                    setBounceFrozen(false)
                    break
                }
                if !pullCommitted {
                    guard t >= pullActivate else { break }
                    pullCommitted = true
                }
                onPull(max(0, t - pullActivate))
            case .ended, .cancelled, .failed:
                if beganAtTop && pullCommitted {
                    onEnd(max(0, t - pullActivate), g.velocity(in: space).y)
                }
                beganAtTop = false
                pullCommitted = false
                setBounceFrozen(false)
            default:
                break
            }
        }
    }
}
#endif

private struct QueuePullGestureModifier: ViewModifier {
    var atTop: Bool
    var enabled: Bool
    var onPull: (CGFloat) -> Void
    var onEnd: (CGFloat, CGFloat) -> Void

    func body(content: Content) -> some View {
#if os(iOS)
        if #available(iOS 18.0, *) {
            content.gesture(QueuePullGesture(atTop: atTop, enabled: enabled,
                                             onPull: onPull, onEnd: onEnd))
        } else {
            content
        }
#else
        content
#endif
    }
}

private struct QueueSnapModifier: ViewModifier {
    var detentTop: CGFloat
    var enabled: Bool

    func body(content: Content) -> some View {
        if enabled, #available(iOS 17.0, *) {
            content.scrollTargetBehavior(QueueSnapBehavior(detentTop: detentTop))
        } else {
            content
        }
    }
}

@available(iOS 17.0, *)
private struct QueueSnapBehavior: ScrollTargetBehavior {
    var detentTop: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let top = detentTop
        let viewportH = context.containerSize.height
        let bottom = max(0, top - viewportH)
        let y = target.rect.minY
        guard viewportH > 1, top - bottom > 40 else { return }
        guard y > bottom, y < top else { return }
        let mid = (top + bottom) / 2
        target.rect.origin.y = y >= mid ? top : bottom
    }
}

// MARK: - Shuffle / repeat pill

struct QueuePill: View {
    let glyph: AppIcon
    let label: LocalizedStringResource
    var active: Bool
    var badge: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    glyph.styled(size: 18)
                    if let badge {
                        Text(badge)
                            .font(.system(size: 9, weight: .heavy))
                            .offset(x: 7, y: -6)
                    }
                }
                Text(label).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .background(
                Capsule().fill(Color.white.opacity(active ? 0.20 : 0.09))
            )
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(active ? 0.28 : 0.12),
                                       lineWidth: 1)
            )
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

#endif
