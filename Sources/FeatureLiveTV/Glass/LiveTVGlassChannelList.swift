#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

enum LiveTVGlassChannelListMetrics {
    static let columns = 3
    static let cardHeight: CGFloat = 104
    static let logoSize = CGSize(width: 150, height: 76)
    static let nameFontSize: CGFloat = 25
    static let subtitleFontSize: CGFloat = 19
    static let numberFontSize: CGFloat = 18
    static let badgeFontSize: CGFloat = 15
    static let liftRoom = CGSize(width: 18, height: 6)
}

struct LiveTVGlassChannelList: View {
    let channels: [LiveTVChannel]
    let model: LiveTVModel
    let layout: LiveTVPreviewLayout
    let selection: LiveTVGuideHeroSelection
    @Binding var hasFocus: Bool
    var plateRequest: Binding<PrototypeGuidePlateRequest?>?
    var exit: (() -> Void)?
    var hasCaptionBand = true
    let watch: (LiveTVChannel) -> Void
    @Environment(\.liveTVGlassLayout) private var glass
    @FocusState private var focused: String?
    @State private var remembered: String?
    @State private var following: String?
    @State private var followTask: Task<Void, Never>?
    @State private var anchorRow = 0

    private typealias Metrics = LiveTVGlassChannelListMetrics

    var body: some View {
        let gap = glass.cellGap
        let cardHeight = glass.ui(Metrics.cardHeight)
        let lift = CGSize(width: glass.ui(Metrics.liftRoom.width), height: glass.ui(Metrics.liftRoom.height))
        let left = glass.leadingInset
        let right = layout.bounds.width - glass.trailingInset - gap
        let slotLeading = layout.contentFrame.minX - layout.bounds.minX
        let rowsNeeded = (channels.count + Metrics.columns - 1) / Metrics.columns
        let built = builtRows
        VStack(spacing: 0) {
            Color.clear.frame(height: hasCaptionBand ? max(0, glass.rulerHeight + glass.rulerRowGap - lift.height) : 0)
            GeometryReader { geometry in
                let fit = max(1, Int((geometry.size.height - 2 * lift.height + gap) / (cardHeight + gap)))
                let rows = min(fit, max(1, rowsNeeded))
                let height = CGFloat(rows) * cardHeight + CGFloat(rows - 1) * gap + 2 * lift.height
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: Metrics.columns),
                            spacing: gap
                        ) {
                            ForEach(channels[builtChannels(built)]) { card($0) }
                        }
                        .scrollTargetLayout()
                        .padding(.horizontal, lift.width)
                        .padding(.top, lift.height + CGFloat(built.lowerBound) * (cardHeight + gap))
                        .padding(.bottom, lift.height + CGFloat(rowsNeeded - built.upperBound) * (cardHeight + gap))
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.viewAligned)
                    .onChange(of: model.guideChannelsRevision) { _, _ in followLineup { proxy.scrollTo($0) } }
                    .onChange(of: plateRequest?.wrappedValue) { _, request in
                        guard request != nil else { return }
                        plateRequest?.wrappedValue = nil
                        let entry = LiveTVChannelListFocus.entry(
                            remembered: remembered, selected: selection.untracked.channelID, channelIDs: channels.map(\.id))
                        if let entry, remembered == nil || !channels[builtChannels(builtRows)].contains(where: { $0.id == entry }) {
                            keepFocus(on: entry) { proxy.scrollTo($0) }
                        } else {
                            focused = entry
                        }
                    }
                }
                .frame(width: right - left + 2 * lift.width, height: height)
                .clipped()
                .overlay {
                    Color.clear
                        .anchorPreference(key: PrototypeGuideListBoundsKey.self, value: .bounds) { $0 }
                        .padding(.vertical, lift.height)
                        .allowsHitTesting(false)
                }
                .padding(.leading, left - slotLeading - lift.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .focusSection()
        .onDisappear { followTask?.cancel() }
        .onChange(of: focused) { _, id in
            if let following, id != following { return }
            settleFocus(id)
        }
    }

    private var builtRows: Range<Int> {
        LiveTVChannelListFocus.builtRows(
            around: anchorRow, rowCount: (channels.count + Metrics.columns - 1) / Metrics.columns)
    }

    private func builtChannels(_ rows: Range<Int>) -> Range<Int> {
        rows.lowerBound * Metrics.columns..<min(channels.count, rows.upperBound * Metrics.columns)
    }

    private func buildCards(around id: String) {
        guard let index = channels[builtChannels(builtRows)].firstIndex(where: { $0.id == id })
            ?? channels.firstIndex(where: { $0.id == id }) else { return }
        let row = LiveTVChannelListFocus.anchorRow(for: index / Metrics.columns)
        if anchorRow != row { anchorRow = row }
    }

    private func settleFocus(_ id: String?) {
        if hasFocus != (id != nil) { hasFocus = id != nil }
        guard let id else { return }
        buildCards(around: id)
        remembered = id
        selection.setChannel(id)
        selection.setRow(LiveTVGuideRowID(channelID: id))
        selection.setProgram(nil)
    }

    private func followLineup(scrollTo: @escaping (String) -> Void) {
        guard hasFocus, let remembered else { return }
        let target = model.listedChannelID(for: remembered)
        guard channels.contains(where: { $0.id == target }) else { return }
        keepFocus(on: target, scrollTo: scrollTo)
    }

    private func keepFocus(on target: String, scrollTo: @escaping (String) -> Void) {
        followTask?.cancel()
        following = target
        buildCards(around: target)
        followTask = Task { @MainActor in
            for _ in 0..<10 {
                scrollTo(target)
                focused = target
                try? await LiveTVTimer.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if focused == target { break }
            }
            following = nil
            settleFocus(focused)
        }
    }

    private func card(_ channel: LiveTVChannel) -> some View {
        Button { watch(channel) } label: {
            LiveTVGlassChannelCard(
                channel: channel,
                content: LiveTVChannelCardContent(channel: channel, measured: channel.measuredResolution(), now: model.now),
                hasMark: model.effectiveLogoURL(for: channel) != nil || model.sportsGlyphSymbol(for: channel) != nil
            )
            .environment(model)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focused($focused, equals: channel.id)
        .onMoveCommand { direction in
            guard direction == .up || direction == .left,
                  let index = channels.firstIndex(where: { $0.id == channel.id }) else { return }
            if LiveTVChannelListFocus.leavesGrid(direction: direction, index: index, columns: Metrics.columns) { exit?() }
        }
        .accessibilityIdentifier("live-tv-channel-card-\(channel.id)")
    }
}

enum LiveTVChannelListFocus {
    static func entry(remembered: String?, selected: String?, channelIDs: [String]) -> String? {
        if let remembered, channelIDs.contains(remembered) { return remembered }
        if let selected, channelIDs.contains(selected) { return selected }
        return channelIDs.first
    }

    static let rowBlock = 40

    static func anchorRow(for row: Int) -> Int { row / rowBlock * rowBlock }

    static func builtRows(around anchorRow: Int, rowCount: Int) -> Range<Int> {
        let anchor = Self.anchorRow(for: min(max(0, anchorRow), max(0, rowCount - 1)))
        return max(0, anchor - rowBlock)..<min(max(0, rowCount), anchor + 2 * rowBlock)
    }

    static func leavesGrid(direction: MoveCommandDirection, index: Int, columns: Int) -> Bool {
        switch direction {
        case .up: index < columns
        case .left: index % columns == 0
        default: false
        }
    }
}


struct LiveTVGlassChannelCard: View {
    let channel: LiveTVChannel
    let content: LiveTVChannelCardContent
    let hasMark: Bool
    var selected = false
    var height: CGFloat?
    @Environment(\.isFocused) private var focused
    @Environment(\.liveTVGlassLayout) private var glass

    private var isFocused: Bool { focused || selected }

    private typealias Metrics = LiveTVGlassChannelListMetrics

    private var ink: Color { isFocused ? LiveTVGlassInk.focusedInk : .white }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: glass.cellRadius, style: .continuous)
        let logo = CGSize(width: glass.ui(Metrics.logoSize.width), height: glass.ui(Metrics.logoSize.height))
        HStack(spacing: glass.ui(14)) {
            if hasMark {
                LiveTVStationMark(channel: channel, plateSize: logo, cornerRadius: 0, usesBareLogo: true)
                    .frame(width: logo.width, height: logo.height)
                    .background {
                        if isFocused {
                            RoundedRectangle(cornerRadius: glass.ui(10), style: .continuous)
                                .fill(LiveTVGlassInk.focusedInk.opacity(0.85))
                        }
                    }
            }
            VStack(alignment: .leading, spacing: glass.ui(4)) {
                Text(verbatim: content.title)
                    .font(PlozzTypography.font(size: glass.ui(Metrics.nameFontSize), weight: .semibold))
                    .lineLimit(content.subtitle == nil ? 1 : 2)
                if let subtitle = content.subtitle {
                    Text(verbatim: subtitle)
                        .font(PlozzTypography.font(size: glass.ui(Metrics.subtitleFontSize), weight: .regular))
                        .foregroundStyle(ink.opacity(isFocused ? 0.7 : 0.6))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: glass.ui(8)) {
                Text(verbatim: String(content.number))
                    .font(PlozzTypography.font(size: glass.ui(Metrics.numberFontSize), weight: .regular).monospacedDigit())
                    .foregroundStyle(ink.opacity(isFocused ? 0.6 : 0.45))
                if !content.badges.isEmpty {
                    LiveTVGlassTagRow(texts: content.badges, size: .row, glass: glass, onLight: isFocused)
                }
            }
        }
        .foregroundStyle(ink)
        .padding(.leading, hasMark ? glass.ui(10) : glass.ui(22))
        .padding(.trailing, glass.ui(22))
        .frame(maxWidth: .infinity)
        .frame(height: height ?? glass.ui(Metrics.cardHeight))
        .background { shape.fill(isFocused ? LiveTVGlassInk.focusedFill : .white.opacity(0.09)) }
        .accessibilityElement(children: .combine)
    }
}
#endif
