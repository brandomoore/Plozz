import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVSetupWelcome: View {
    let addPlaylist: () -> Void
    let useServer: () -> Void
    var issue: LocalizedStringResource? = nil
    var serverStatuses: [LiveTVServerEnrollmentStatus] = []
    var retryServers: (() -> Void)?
    var createChannel: (() -> Void)?
    var retryLibrary: (() -> Void)?
    var automaticChannels: LiveTVAutomaticChannelsState? = nil
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                    #if os(tvOS)
                    let width = min(geometry.size.width - 2 * PlozzTheme.Spacing.xLarge, 1560)
                    let wide = width >= 980 && !typeSize.isAccessibilitySize
                    let layout = wide ? AnyLayout(HStackLayout(spacing: PlozzTheme.Spacing.large))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: PlozzTheme.Spacing.large))
                    layout {
                        VStack(alignment: .leading, spacing: PlozzTheme.Spacing.small) {
                            Text("Live TV").font(.headline).foregroundStyle(palette.secondaryText)
                            Text("Add your channels").font(.largeTitle.weight(.semibold))
                                .foregroundStyle(palette.primaryText)
                                .accessibilityAddTraits(.isHeader)
                        }
                        .frame(width: wide ? width * 0.34 : nil, alignment: .leading)
                        if wide {
                            HStack { Divider() }
                                .accessibilityHidden(true)
                        }
                        choices
                    }
                    .padding(wide ? PlozzTheme.Spacing.xxxLarge : PlozzTheme.Spacing.large)
                    .background { panel }
                    #else
                    Text("Set up Live TV").font(.largeTitle.weight(.semibold))
                        .foregroundStyle(palette.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    choices
                        .padding(PlozzTheme.Spacing.medium)
                        .background { panel }
                    #endif
                    Text("Connect channels you are authorized to access. Plozz does not provide TV content or channel subscriptions.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        #if os(tvOS)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        #endif
                    feedback
                }
                .fixedSize(horizontal: false, vertical: true)
                #if os(tvOS)
                .frame(maxWidth: 1560)
                .padding(PlozzTheme.Spacing.xLarge)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                #else
                .frame(maxWidth: 640)
                .padding(PlozzTheme.Spacing.medium)
                .frame(maxWidth: .infinity)
                #endif
            }
            .scrollIndicators(.hidden)
        }
        .tint(palette.accent)
        .accessibilityIdentifier("live-tv-source-welcome")
    }

    private var panel: some View {
        Color.clear
            .plozzGlassPanel(cornerRadius: PlozzTheme.Metrics.Radius.panel + PlozzTheme.Spacing.medium, scrimOpacity: 0)
            .environment(\.plozzReduceTransparency, reduceTransparency || reducePanelGlass)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var choiceDivider: some View {
        Divider()
            .padding(.horizontal, PlozzTheme.Spacing.medium)
            .accessibilityHidden(true)
    }

    private var choices: some View {
        #if os(tvOS)
        let gap = PlozzTheme.Spacing.large
        #else
        let gap = PlozzTheme.Spacing.small
        #endif
        return VStack(spacing: gap / 2) {
            LiveTVSetupRow(action: addPlaylist) {
                Text("M3U playlist or Xtream")
            }
            .accessibilityIdentifier("live-tv-setup-playlist")
            choiceDivider
            LiveTVSetupRow(detail: "Use your server’s live channels.", action: useServer) {
                LiveTVSetupProviderNames()
            }
            .accessibilityLabel(Text("Jellyfin, Emby, or Plex"))
            .accessibilityHint(Text("Use your server’s live channels."))
            .accessibilityIdentifier("live-tv-setup-server")
            if let createChannel {
                choiceDivider
                LiveTVSetupRow(detail: "Automatically generate channels from your library.", action: createChannel) {
                    Text("Plozz channels")
                }
                .accessibilityLabel(automaticChannels?.enabled == true
                    ? Text("Manage Plozz channels") : Text("Enable Plozz channels"))
                .accessibilityHint(Text("Automatically generate channels from your library."))
                .accessibilityIdentifier("live-tv-setup-library")
            }
        }
        #if os(tvOS)
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        #else
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder private var feedback: some View {
        if let automaticChannels, automaticChannels.needsEmptyState {
            LiveTVAutomaticChannelsStatusView(state: automaticChannels)
        }
        if let issue {
            Label { Text(issue) } icon: { Image(systemName: "exclamationmark.triangle") }
            if let retryLibrary {
                Button("Retry Plozz channels", action: retryLibrary)
                    .plozzActionButton(role: .secondary)
            }
        }
        ForEach(serverStatuses) { status in
            LiveTVEnrollmentStatusRow(status: status)
        }
        if serverStatuses.contains(where: { $0.failure != nil }), let retryServers {
            Button("Retry", action: retryServers)
                .plozzActionButton(role: .secondary)
        }
    }
}

private struct LiveTVSetupRow<Title: View>: View {
    var detail: LocalizedStringResource?
    let action: () -> Void
    @ViewBuilder let title: () -> Title

    var body: some View {
        Button(action: action) {
            HStack(spacing: PlozzTheme.Spacing.small) {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.xxSmall) {
                    title().font(.headline)
                    if let detail {
                        Text(detail).font(.subheadline).settingsRowSecondary()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold))
                    .settingsRowSecondary().accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, PlozzTheme.Spacing.medium)
            #if os(tvOS)
            .padding(.vertical, PlozzTheme.Spacing.medium)
            .frame(minHeight: 112)
            #else
            .padding(.vertical, PlozzTheme.Spacing.medium)
            .frame(minHeight: 64)
            #endif
            .contentShape(.rect(cornerRadius: PlozzTheme.Metrics.Radius.panel))
        }
        #if os(tvOS)
        .clipShape(.rect(cornerRadius: PlozzTheme.Metrics.Radius.panel))
        #endif
    }
}

private struct LiveTVSetupProviderNames: View {
    @ScaledMetric(relativeTo: .headline) private var markSize: CGFloat = {
        #if os(tvOS)
        32
        #else
        20
        #endif
    }()

    var body: some View {
        WrappingHStackLayout(spacing: PlozzTheme.Spacing.small, lineSpacing: PlozzTheme.Spacing.xxSmall) {
            ForEach([ProviderKind.jellyfin, .emby, .plex], id: \.self) { provider in
                HStack(spacing: PlozzTheme.Spacing.xxSmall) {
                    ProviderBrandMark(provider: provider, size: markSize, showsBackground: false)
                        .accessibilityHidden(true)
                    Text(verbatim: provider.displayName)
                }
            }
        }
    }
}

private struct LiveTVEnrollmentStatusRow: View {
    let status: LiveTVServerEnrollmentStatus
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            Label(status.choice.name, systemImage: "server.rack")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
            #else
            Text(status.choice.name).font(.headline)
            #endif
            if status.phase == .loading {
                ProgressView("Checking Live TV access...")
            } else if let failure = status.failure {
                Text(failure.userDescription).settingsRowSecondary()
            } else if let availability = status.availability {
                LiveTVServerAvailabilitySummary(availability: availability)
            }
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.separator).frame(height: 1)
        }
        #endif
    }
}
