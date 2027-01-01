#if os(tvOS)
import CoreModels
import FeatureLiveTVCore
import Foundation

struct LiveTVGlassChannelPanelContent: Equatable {
    struct Now: Equatable {
        var title: String
        var meta: String
        var progress: Double?
        var description: String?
    }

    var channelName: String
    var matchup: LiveTVGlassMatchup?
    var logoURL: URL?
    var logoNeedsDarkBackground = false
    var placeholderScreeningKey: String?
    var qualityBadge: String?
    var isEvent = false
    var numberText: String

    static func numberText(forChannelNumber number: Int, isEvent: Bool) -> String {
        isEvent ? "" : String(number)
    }

    static func sourceNames(playlistSourceID: String?, playlists: [(id: String, name: String)]) -> [String] {
        guard playlists.count > 1, let playlistSourceID,
              let name = playlists.first(where: { $0.id == playlistSourceID })?.name, !name.isEmpty else { return [] }
        return [name]
    }
    var sourceNames: [String] = []
    var now: Now?
    var isFavorite: Bool
    var canChangeLogo = false
    var reminder: Reminder?
    struct Reminder: Equatable {
        var isSet: Bool
    }
    var watchTitle: LocalizedStringResource
    var canWatch = true
    var canWatchFromStart = false
    var offersGuideTime = false

    static func canWatchFromStart(channel: LiveTVChannel, headline: LiveTVProgram?, now: Date) -> Bool {
        guard let headline, LiveTVProgramPhase(program: headline, now: now) == .onNow else { return false }
        return channel.canReplay(headline, at: now)
    }

    static func offersGuideTime(channel: LiveTVChannel, isSearching: Bool) -> Bool {
        !isSearching && channel.replayAvailability != nil
    }

    var upcoming: [LiveTVGlassUpcomingProgram]
}

import CoreUI
import SwiftUI

struct LiveTVGlassChannelPanel: View {
    enum Control: Hashable {
        case remind, watch, multiview, favorite, changeLogo, watchFromStart, guideTime
        case upcoming(String)

        static func first(showsReminder: Bool, canWatch: Bool) -> Control {
            showsReminder ? .remind : canWatch ? .watch : .multiview
        }
    }

    let content: LiveTVGlassChannelPanelContent
    let canvasHeight: CGFloat
    let onWatch: () -> Void
    let onMultiview: () -> Void
    let onToggleFavorite: () -> Void
    var onChangeLogo: (() -> Void)?
    var onRemind: (() -> Void)?
    var onWatchFromStart: (() -> Void)?
    var onGuideTime: (() -> Void)?
    var onSelectUpcoming: ((String) -> Void)?
    let onClose: () -> Void

    var lastControl: LastControl?
    @FocusState private var focused: Control?

    @MainActor final class LastControl {
        var control: Control?
    }
    @Environment(\.liveTVGlassLayout) private var glass

    private var contentWidth: CGFloat { LiveTVGlassChannelPanelLayout.contentWidth(glass) }

    private var showsReminder: Bool { content.reminder != nil && onRemind != nil }
    private var showsReplayActions: Bool { onWatchFromStart != nil || onGuideTime != nil }
    private var firstControl: Control { .first(showsReminder: showsReminder, canWatch: content.canWatch) }

    var body: some View {
        let room = LiveTVGlassChannelPanelLayout.upcomingRoom(
            canvasHeight: canvasHeight,
            content: LiveTVGlassChannelPanelLayout.content(
                title: content.now?.title, description: content.now?.description, hasMatchupCard: content.matchup != nil,
                hasProviders: !content.sourceNames.isEmpty, hasTags: false,
                isEvent: content.isEvent, hasEventService: !content.channelName.isEmpty,
                hasReplayActions: showsReplayActions, layout: glass),
            layout: glass)
        let rows = LiveTVGlassChannelPanelLayout.upcomingRows(content.upcoming, room: room)
        LiveTVGlassUnitScale(scale: glass.uiScale) { panel(rows: rows) }
    }

    private func panel(rows: [LiveTVGlassUpcomingRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            nowBlock
            actions
            if showsReplayActions { replayActions }
            if !rows.isEmpty { upcoming(rows) }
        }
        .padding(LiveTVGlassChannelPanelLayout.padding)
        .frame(width: LiveTVGlassChannelPanelLayout.unitWidth(glass), alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: LiveTVGlassChannelPanelLayout.cornerRadius)
        .focusSection()
        .defaultFocus($focused, lastControl?.control ?? firstControl)
        .onExitCommand { TVBackConsumption.closePanel("channelPanel") { onClose() } }
        .background { LiveTVGlassPanelLeftPressObserver(onClose: onClose) }
        .onAppear { focused = lastControl?.control ?? firstControl }
        .onChange(of: focused) { _, control in
            if let control { lastControl?.control = control }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let matchup = content.matchup {
                LiveTVGlassMatchupCard(matchup: matchup)
                nameLine.padding(.top, 16)
            } else if content.isEvent {
                if !content.channelName.isEmpty {
                    Text(content.channelName)
                        .font(PlozzTypography.font(size: 36, weight: .bold))
                        .tracking(-0.36)
                        .lineLimit(1)
                        .frame(maxWidth: contentWidth - 60, alignment: .leading)
                }
            } else if content.logoURL != nil {
                ChannelLogoArtwork(
                    name: content.channelName, logoURL: content.logoURL,
                    size: CGSize(width: (contentWidth * 0.72).rounded(), height: 124), cornerRadius: 0, artworkInset: 0,
                    style: .panelLeading(qualityBadge: content.qualityBadge),
                    logoNeedsDarkBackground: content.logoNeedsDarkBackground,
                    placeholderScreeningKey: content.placeholderScreeningKey
                )
                nameLine.padding(.top, 16)
            } else {
                Text(content.channelName)
                    .font(PlozzTypography.font(size: 36, weight: .bold))
                    .tracking(-0.36)
                    .lineLimit(1)
                    .frame(maxWidth: contentWidth - 60, alignment: .leading)
                if !content.numberText.isEmpty {
                    Text(content.numberText)
                        .font(PlozzTypography.font(size: 27, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.46))
                        .padding(.top, 12)
                }
            }
            if !content.sourceNames.isEmpty, !namesFollowNumber {
                LiveTVGlassSourceLabels(names: content.sourceNames).padding(.top, 12)
            }
        }
        .padding(.bottom, content.isEvent && content.channelName.isEmpty ? 0 : 44)
    }

    private var namesFollowNumber: Bool { content.matchup != nil || (!content.isEvent && content.logoURL != nil) }

    private var nameLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { numberAndName; LiveTVGlassSourceLabels(names: content.sourceNames) }
            VStack(alignment: .leading, spacing: 12) { numberAndName; LiveTVGlassSourceLabels(names: content.sourceNames) }
        }
    }

    private var numberAndName: some View {
        HStack(spacing: 19) {
            if !content.numberText.isEmpty {
                Text(content.numberText).monospacedDigit().foregroundStyle(.white.opacity(0.46))
            }
            Text(content.channelName).foregroundStyle(.white.opacity(0.7))
        }
        .font(PlozzTypography.font(size: 27, weight: .semibold))
        .lineLimit(1)
    }

    @ViewBuilder
    private var nowBlock: some View {
        if let now = content.now {
            VStack(alignment: .leading, spacing: 0) {
                Text(now.title)
                    .font(PlozzTypography.font(size: 52, weight: .bold))
                    .tracking(-0.78)
                    .lineLimit(LiveTVGlassChannelPanelLayout.titleLineLimit(isEvent: content.isEvent))
                    .lineSpacing(-4.8)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, -2.4)
                HStack(spacing: 16) {
                    if let progress = now.progress {
                        ProgressView(value: min(max(progress, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(.white)
                            .frame(width: 140)
                    }
                    Text(now.meta).monospacedDigit()
                }
                .font(PlozzTypography.font(size: 29, weight: .regular))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.top, 16)
                if let description = now.description, !description.isEmpty {
                    Text(description)
                        .font(PlozzTypography.font(size: 29, weight: .regular))
                        .lineSpacing(4.5)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(3)
                        .padding(.top, 24)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("No guide information")
                .font(PlozzTypography.font(size: 29, weight: .regular))
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    private var actions: some View {
        HStack(spacing: 16) {
            if let reminder = content.reminder, let onRemind {
                Button(action: onRemind) {
                    LiveTVGlassActionLabel(kind: .reminder(isSet: reminder.isSet))
                }
                .focused($focused, equals: .remind)
                .accessibilityLabel(Text(reminder.isSet ? "Reminder Set" : "Remind Me"))
                .accessibilityIdentifier("live-tv-panel-remind")
                .liveTVGlassLeftPressStop(.firstControl)
            }
            Button(action: onWatch) {
                LiveTVGlassActionLabel(kind: .pill(content.watchTitle))
            }
            .disabled(!content.canWatch)
            .focused($focused, equals: .watch)
            .accessibilityIdentifier("live-tv-panel-watch")
            .liveTVGlassLeftPressStop(firstControl == .watch ? .firstControl : nil)
            if content.reminder == nil {
                Button(action: onMultiview) {
                    LiveTVGlassActionLabel(kind: .icon(.multiview))
                }
                .focused($focused, equals: .multiview)
                .accessibilityLabel(Text("Add to Multiview"))
                .accessibilityIdentifier("live-tv-panel-multiview")
                .liveTVGlassLeftPressStop(firstControl == .multiview ? .firstControl : nil)
            }
            Button(action: onToggleFavorite) {
                LiveTVGlassActionLabel(kind: .icon(.star, filled: content.isFavorite))
            }
            .focused($focused, equals: .favorite)
            .accessibilityLabel(Text(content.isFavorite ? "Remove from Favorites" : "Add to Favorites"))
            .accessibilityIdentifier("live-tv-panel-favourite")
            if let onChangeLogo {
                Button(action: onChangeLogo) {
                    LiveTVGlassActionLabel(kind: .symbol("photo"))
                }
                .focused($focused, equals: .changeLogo)
                .accessibilityLabel(Text("Change Logo"))
                .accessibilityIdentifier("live-tv-info-change-logo")
            }
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .padding(.top, 40)
    }

    private var replayActions: some View {
        HStack(spacing: 16) {
            if let onWatchFromStart {
                Button(action: onWatchFromStart) {
                    LiveTVGlassActionLabel(kind: .symbol("backward.end"))
                }
                .focused($focused, equals: .watchFromStart)
                .accessibilityLabel(Text("Watch from Start"))
                .accessibilityIdentifier("live-tv-panel-watch-from-start")
                .liveTVGlassLeftPressStop(.firstControl)
            }
            if let onGuideTime {
                Button(action: onGuideTime) {
                    LiveTVGlassActionLabel(kind: .symbol("clock"))
                }
                .focused($focused, equals: .guideTime)
                .accessibilityLabel(Text("Guide time"))
                .accessibilityIdentifier("live-tv-panel-guide-time")
                .liveTVGlassLeftPressStop(onWatchFromStart == nil ? .firstControl : nil)
            }
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .padding(.top, 16)
    }

    private func upcoming(_ rows: [LiveTVGlassUpcomingRow]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionLabel("Upcoming", height: LiveTVGlassChannelPanelLayout.labelHeight)
            ForEach(rows) { row in
                switch row {
                case .separator:
                    sectionLabel("Tomorrow", height: LiveTVGlassChannelPanelLayout.separatorHeight)
                case let .program(program):
                    Button { onSelectUpcoming?(program.id) } label: {
                        LiveTVGlassUpcomingLabel(program: program)
                    }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focused, equals: .upcoming(program.id))
                    .frame(height: LiveTVGlassChannelPanelLayout.upcomingRowHeight)
                    .liveTVGlassLeftPressStop(.upcomingRow)
                }
            }
        }
        .padding(.top, LiveTVGlassChannelPanelLayout.sectionSpacing)
    }

    private func sectionLabel(_ text: LocalizedStringResource, height: CGFloat) -> some View {
        Text(text)
            .font(PlozzTypography.font(size: 23, weight: .semibold))
            .foregroundStyle(.white.opacity(0.46))
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .bottomLeading)
            .padding(.bottom, 6)
    }
}

private struct LiveTVGlassActionLabel: View {
    enum Kind { case pill(LocalizedStringResource), reminder(isSet: Bool), icon(LiveTVGlassQuickMenuGlyph, filled: Bool = false), symbol(String) }
    let kind: Kind
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        content
            .frame(height: 60)
            .background { background }
            .scaleEffect(isFocused ? 1.07 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.4 : 0), radius: 20, x: 0, y: 14)
            .animation(.easeOut(duration: 0.15), value: isFocused)
    }

    @ViewBuilder
    private var background: some View {
        switch kind {
        case .pill:
            Capsule().fill(Color.white)
        case .icon, .symbol, .reminder:
            if isFocused {
                Capsule().fill(Color.white)
            } else {
                Capsule().fill(Color.black.opacity(0.3))
                    .overlay { Capsule().fill(LinearGradient(colors: [.white.opacity(0.1), .white.opacity(0.05)], startPoint: .top, endPoint: .bottom)) }
                    .overlay { Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1) }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case let .pill(title):
            HStack(spacing: 12) {
                glyph(.play, size: 27.6, filled: true)
                Text(title).font(PlozzTypography.font(size: 24, weight: .semibold)).tracking(-0.12)
            }
            .foregroundStyle(Color.black)
            .padding(.leading, 24)
            .padding(.trailing, 30)
        case let .reminder(isSet):
            Image(systemName: isSet ? "bell.fill" : "bell")
                .font(PlozzTypography.font(size: 26, weight: .semibold))
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .frame(width: 60)
        case let .icon(glyph, filled):
            self.glyph(glyph, size: 26, filled: filled)
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .frame(width: 60)
        case let .symbol(name):
            Image(systemName: name)
                .font(PlozzTypography.font(size: 26, weight: .regular))
                .foregroundStyle(isFocused ? Color.black : Color.white)
                .frame(width: 60)
        }
    }

    private func glyph(_ glyph: LiveTVGlassQuickMenuGlyph, size: CGFloat, filled: Bool) -> some View {
        LiveTVGlassMockupShape(glyph: glyph)
            .stroke(style: StrokeStyle(lineWidth: size * (glyph == .play ? 2.2 : 1.7) / 24, lineCap: .round, lineJoin: .round))
            .background { if filled || glyph == .play { LiveTVGlassMockupShape(glyph: glyph).fill() } }
            .frame(width: size, height: size)
    }
}

struct LiveTVGlassSourceLabels: View {
    let names: [String]
    var fontSize: CGFloat = 20

    var body: some View {
        HStack(spacing: fontSize * 0.5) {
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                Text(verbatim: name)
                    .font(PlozzTypography.font(size: fontSize, weight: .semibold))
                    .tracking(fontSize * 0.01)
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                    .padding(.horizontal, fontSize * 0.48)
                    .frame(height: fontSize * 1.5)
                    .background(RoundedRectangle(cornerRadius: fontSize * 0.34, style: .continuous).fill(.white.opacity(0.15)))
            }
        }
        .fixedSize()
    }
}

private struct LiveTVGlassUpcomingLabel: View {
    let program: LiveTVGlassUpcomingProgram
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 20) {
            Text(program.title)
                .font(PlozzTypography.font(size: 29, weight: isFocused ? .semibold : .medium))
                .foregroundStyle(.white.opacity(isFocused ? 1 : 0.85))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(program.timeText)
                .font(PlozzTypography.font(size: 29, weight: .regular).monospacedDigit())
                .foregroundStyle(.white.opacity(isFocused ? 0.7 : 0.46))
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(isFocused ? .white.opacity(0.2) : .clear))
        .padding(.horizontal, -20)
        .scaleEffect(isFocused ? 1.03 : 1)
        .animation(.easeOut(duration: 0.15), value: isFocused)
    }
}

#Preview("Channel panel") {
    LiveTVGlassChannelPanel(
        content: .init(
            channelName: "Now TV Sport", logoURL: nil, numberText: "102",
            sourceNames: ["Provider A"],
            now: .init(
                title: "Premier League Live", meta: "42 min left", progress: 0.6,
                description: "Live coverage of the weekend's biggest fixture."
            ),
            isFavorite: false, watchTitle: "Watch",
            upcoming: [
                .init(id: "1", title: "Match of the Day", timeText: "9:30", startsTomorrow: false),
                .init(id: "2", title: "Soccer Saturday", timeText: "12:00", startsTomorrow: true)
            ]
        ),
        canvasHeight: 1080,
        onWatch: {}, onMultiview: {}, onToggleFavorite: {}, onClose: {}
    )
    .padding(40)
    .background(Color.black)
}
#endif
