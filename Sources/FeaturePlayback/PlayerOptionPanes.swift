#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import CoreUI
import CoreModels

struct PlayerOptionsDivider: View {
    @Environment(\.plozzHDRDisplayActive) private var hdrDisplayActive

    var body: some View {
        Color.primary.opacity(hdrDisplayActive ? 0.10 : 0.16)
            .frame(height: PlozzFrostedSurface.dividerHeight)
    }
}

struct PlayerMenuRowStack: View {
    let rows: [PlayerControls.TrackRow]
    let palette: ThemePalette
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    @State private var lazyTracks: Bool

    init(
        rows: [PlayerControls.TrackRow], palette: ThemePalette,
        focus: FocusState<PlayerControls.FocusSlot?>.Binding, subtitleTracks: Bool = false
    ) {
        self.rows = rows
        self.palette = palette
        _focus = focus
        // Native focus cannot reach an unrealized selected row. Changing stack types after
        // selection would replace the focused button.
        _lazyTracks = State(initialValue: subtitleTracks && (rows.firstIndex(where: \.isSelected) ?? 0) == 0)
    }

    var body: some View {
        if lazyTracks {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    compactSelectableRow(row)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: rows.contains { $0.versionPresentation != nil } ? 12 : 2) {
                rowContent
            }
        }
    }

    private var rowContent: some View {
        ForEach(rows) { row in
            if row.startsSection {
                PlayerOptionsDivider()
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .accessibilityHidden(true)
            }
            if let presentation = row.versionPresentation {
                MediaVersionChoiceButton(
                    presentation: presentation,
                    isSelected: row.isSelected,
                    isFocused: focus == .row(row.id),
                    action: row.action
                )
                .accessibilityIdentifier("player-option-row-\(row.id)")
                .focused($focus, equals: .row(row.id))
            } else if let submenu = row.submenu {
                PlayerOptionsRow(row: submenu, palette: palette, focus: $focus, titleLineLimit: 2)
            } else if row.isToggle {
                compactToggleRow(row)
            } else {
                compactSelectableRow(row)
            }
        }
    }

    private func compactSelectableRow(_ row: PlayerControls.TrackRow) -> some View {
        Button(action: row.action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    #if os(tvOS)
                    if row.marqueeTitle {
                        MarqueeText(text: row.title, isFocused: focus == .row(row.id))
                    } else {
                        row.title.font(.body).lineLimit(row.titleLineLimit)
                    }
                    #else
                    row.title.font(.body).lineLimit(row.titleLineLimit)
                    #endif
                    if let facts = row.facts {
                        facts
                            .font(.caption2)
                            .playerMenuRowSecondary()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let subtitle = row.subtitle {
                        subtitle
                            .font(.caption2)
                            .playerMenuRowSecondary()
                            .lineLimit(2)
                            .truncationMode(row.facts == nil ? .tail : .middle)
                    }
                }
                .multilineTextAlignment(.leading)
                if row.isExternal {
                    ExternalSubtitleBadge()
                }
                Spacer(minLength: 8)
                if row.isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .playerMenuRowMark(isSelected: true, accent: palette.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerMenuRowButtonStyle())
        .accessibilityIdentifier("player-option-row-\(row.id)")
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
        .focusEffectDisabled()
        .focused($focus, equals: .row(row.id))
    }

    private func compactToggleRow(_ row: PlayerControls.TrackRow) -> some View {
        Button(action: row.action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    row.title.font(.body.weight(.medium)).lineLimit(1)
                    if let subtitle = row.subtitle {
                        subtitle
                            .font(.caption2)
                            .playerMenuRowSecondary()
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if row.isUpdating {
                    ProgressView()
                } else {
                    Image(systemName: row.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body)
                        .playerMenuRowMark(isSelected: row.isSelected, accent: palette.accent)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlayerMenuRowButtonStyle())
        #if os(tvOS)
        .accessibilityIdentifier("player-option-row-\(row.id)")
        .accessibilityValue(row.isUpdating ? Text("Updating") : (row.isSelected ? Text("On") : Text("Off")))
        #endif
        .focusEffectDisabled()
        .focused($focus, equals: .row(row.id))
    }
}

struct AudioPaneView: View {
    /// Focus slot of the Sonos Night row. Track rows count up from 0 and the system rows count
    /// down from -100, so this is clear of both.
    static let sonosSlot = -300

    let rows: [PlayerControls.TrackRow]
    let palette: ThemePalette
    @FocusState.Binding var focus: PlayerControls.FocusSlot?
    let close: () -> Void
    /// Present while a Sonos speaker is being controlled for this player.
    @Environment(SonosPlaybackSession.self) private var sonos: SonosPlaybackSession?

    /// Sonos owns the late-night volume while it is active, so Apple's own switch is hidden.
    private var visibleRows: [PlayerControls.TrackRow] {
        #if os(tvOS)
        guard sonos != nil else { return rows }
        return rows.filter { $0.id != SystemPlaybackAudioSetting.reduceLoudSounds.rawValue }
        #else
        return rows
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let sonos {
                SonosAudioMenuSection(session: sonos, slot: Self.sonosSlot, palette: palette, focus: $focus)
                    .padding(.horizontal, 14)
            }
            tracks
        }
    }

    @ViewBuilder
    private var tracks: some View {
        let rows = visibleRows
        if rows.isEmpty {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 12) {
                Text("No audio controls available")
                    .font(.title3)
                    .plozzForeground(.secondary)
                Button("Back", action: close)
                    .buttonStyle(PlayerMenuRowButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .subBack)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            #else
            Text("No alternate audio")
                .font(.title3)
                .plozzForeground(.secondary)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
            #endif
        } else {
            PlayerMenuRowStack(rows: rows, palette: palette, focus: $focus)
                .padding(.horizontal, 14)
        }
    }
}
#endif
