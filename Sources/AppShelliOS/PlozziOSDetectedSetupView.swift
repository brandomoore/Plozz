#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

@MainActor
struct PlozziOSDetectedSetupView: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.locale) private var locale
    let appModel: PlozziOSAppModel
    let servers: [SyncedAccountDescriptor]
    let onSetUpFromDevice: () -> Void
    let onSetUpLater: () -> Void

    private var serverGroups: [SyncedServerAccountGroup] {
        SyncedServerAccountGroup.groups(
            from: servers,
            localAccounts: appModel.accountsProviders.accounts
        )
    }
    private var localServerKeys: Set<String> {
        Set(appModel.accountsProviders.accounts.map {
            SyncedServerAccountGroup.physicalServerKey(
                provider: $0.server.provider,
                serverID: $0.server.id,
                fallbackURL: $0.server.baseURL
            )
        })
    }
    private var existingServerGroups: [SyncedServerAccountGroup] {
        serverGroups.filter { localServerKeys.contains($0.id) }
    }
    private var newServerGroups: [SyncedServerAccountGroup] {
        serverGroups.filter { !localServerKeys.contains($0.id) }
    }
    private var originName: String? {
        var seen = Set<String>()
        let names = servers.compactMap { descriptor in
            let name = descriptor.originDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return name?.isEmpty == false ? name : nil
        }.filter { seen.insert($0).inserted }
        return names.isEmpty ? nil : names.formatted(.list(type: .and).locale(locale))
    }

    private var originIcon: String {
        let kinds = Set(servers.compactMap(\.originDeviceKind))
        switch kinds.count == 1 ? kinds.first : nil {
        case "tv": return "appletv.fill"
        case "pad": return "ipad"
        case "phone": return "iphone"
        case "mac": return "desktopcomputer"
        default: return "display"
        }
    }

    private var isWide: Bool { hSize == .regular }

    var body: some View {
        ZStack {
            AppBackground(palette: palette)
            GeometryReader { geo in
                ScrollView {
                    Group {
                        if isWide {
                            HStack(alignment: .center, spacing: 64) {
                                branding
                                    .frame(maxWidth: .infinity)
                                card
                                    .frame(maxWidth: .infinity)
                            }
                            .frame(minHeight: geo.size.height)
                        } else {
                            VStack(spacing: 32) {
                                Spacer(minLength: geo.size.height * 0.06)
                                branding
                                card
                                Spacer(minLength: 24)
                            }
                            .frame(maxWidth: 500)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: geo.size.height)
                        }
                    }
                    .padding(.horizontal, isWide ? 56 : 24)
                }
            }
        }
    }

    private var branding: some View {
        PlozzOnboardingLogo()
            .frame(width: 184, height: 88)
            .accessibilityHidden(true)
    }

    private var card: some View {
        VStack(spacing: 0) {
            header

            VStack(spacing: 0) {
                ForEach(Array(serverGroups.prefix(4))) { group in
                    serverRow(group)
                    if group.id != serverGroups.prefix(4).last?.id { divider }
                }
                if serverGroups.count > 4 {
                    divider
                    Text("+ \(serverGroups.count - 4) more")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                }
            }
            .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .padding(.top, 22)

            actions
                .padding(.top, 24)
        }
    }

    private var header: some View {
        ServerImportHeading(content: importContent, deviceName: originName, deviceIcon: originIcon)
    }

    private var importContent: ServerImportHeading.Content {
        if newServerGroups.isEmpty {
            return servers.count == 1 ? .account : .accounts
        }
        if !existingServerGroups.isEmpty {
            return .setup
        }
        return serverGroups.count == 1 ? .server : .servers
    }

    private func serverRow(_ group: SyncedServerAccountGroup) -> some View {
        HStack(spacing: 14) {
            ProviderBrandMark(
                provider: group.provider, size: 34,
                mediaShareTransport: group.mediaShareTransportKind
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(group.serverName)
                    .font(.headline)
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                userSummary(for: group)
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func userSummary(for group: SyncedServerAccountGroup) -> Text {
        let names = group.userNames
        guard !names.isEmpty else { return Text(verbatim: group.provider.displayName) }
        let joined = names.formatted(.list(type: .and).locale(locale))
        return names.count == 1 ? Text("Account: \(joined)") : Text("Accounts: \(joined)")
    }

    private var divider: some View {
        Rectangle().fill(palette.cardBorder).frame(height: 1)
            .padding(.horizontal, 1)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button(action: onSetUpFromDevice) {
                Text(importContent.primaryAction)
                .fontWeight(.semibold)
                .foregroundStyle(palette.onAccent)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button(action: onSetUpLater) {
                Text("Import later in Settings")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.large)
        .tint(palette.accent)
    }
}
#endif
