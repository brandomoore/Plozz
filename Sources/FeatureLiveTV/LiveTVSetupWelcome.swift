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
                    let layout = wide ? AnyLayout(HStackLayout(spacing: PlozzTheme.Spacing.xxxLarge))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: PlozzTheme.Spacing.large))
                    layout {
                        heading(stacked: wide)
                            .frame(width: wide ? width * 0.28 : nil)
                        choices
                    }
                    .padding(wide ? PlozzTheme.Spacing.xxxLarge : PlozzTheme.Spacing.large)
                    .background { panel }
                    #else
                    heading()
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

    private func heading(stacked: Bool = false) -> some View {
        let title = stacked
            ? Text("Set up\nLive TV", comment: "Wide TV setup heading. Break the phrase across two balanced lines.")
            : Text("Set up Live TV")
        return title
            .font(.largeTitle.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text("Set up Live TV"))
            .accessibilityAddTraits(.isHeader)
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
            LiveTVSetupRow(action: useServer) {
                LiveTVSetupProviderNames()
            }
            .accessibilityLabel(Text("Jellyfin, Emby, Plex"))
            .accessibilityHint(Text("Use your server’s live channels."))
            .accessibilityIdentifier("live-tv-setup-server")
            if let createChannel {
                choiceDivider
                LiveTVSetupRow(action: createChannel) {
                    if automaticChannels?.enabled == true {
                        Text("Manage Plozz channels")
                    } else {
                        Text("Automatically generate channels from your libraries")
                    }
                }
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
    let action: () -> Void
    @ViewBuilder let title: () -> Title

    var body: some View {
        Button(action: action) {
            HStack(spacing: PlozzTheme.Spacing.small) {
                title()
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.subheadline.weight(.semibold))
                    .settingsRowSecondary().accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, PlozzTheme.Spacing.medium)
            .padding(.vertical, PlozzTheme.Spacing.medium)
            #if os(tvOS)
            .frame(minHeight: 112)
            #else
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
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .headline) private var markSize: CGFloat = {
        #if os(tvOS)
        32
        #else
        20
        #endif
    }()

    var body: some View {
        #if os(tvOS)
        let spacing = PlozzTheme.Spacing.small
        #else
        let spacing = PlozzTheme.Spacing.xSmall
        #endif
        let list = String(localized: LocalizedStringResource("Jellyfin, Emby, Plex", locale: locale)) // l10n:content - Keep each localized separator with its brand mark when the row wraps.
        WrappingHStackLayout(spacing: spacing, lineSpacing: PlozzTheme.Spacing.xxSmall) {
            ForEach([ProviderKind.jellyfin, .emby, .plex], id: \.self) { provider in
                let name = provider.displayName
                let punctuation = list.range(of: name).map { list[$0.upperBound...].prefix(while: \.isPunctuation) } ?? ""
                HStack(spacing: PlozzTheme.Spacing.xxSmall) {
                    ProviderBrandMark(provider: provider, size: markSize, showsBackground: false)
                        .accessibilityHidden(true)
                    Text(verbatim: name + punctuation)
                }
            }
        }
    }
}

private struct LiveTVEnrollmentStatusRow: View {
    let status: LiveTVServerEnrollmentStatus
    @Environment(\.themePalette) private var palette
    @Environment(ProfilesModel.self) private var profiles: ProfilesModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if os(iOS)
            Label(profiles?.activeProfile.sourceNames?[status.choice.id] ?? status.choice.name, systemImage: "server.rack")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
            #else
            Text(verbatim: profiles?.activeProfile.sourceNames?[status.choice.id] ?? status.choice.name).font(.headline)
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
