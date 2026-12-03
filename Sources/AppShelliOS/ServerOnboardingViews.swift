#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

struct ServerProviderChoices: View {
    let onSelect: (ProviderKind) -> Void

    var body: some View {
        SettingsSectionGroup {
            ForEach([ProviderKind.jellyfin, .plex, .emby, .silo, .mediaShare, .iptv], id: \.self) { provider in
                Button {
                    onSelect(provider)
                } label: {
                    HStack(spacing: 16) {
                        ProviderBrandMark(provider: provider, size: 40)
                            .accessibilityHidden(true)
                        Text(verbatim: provider.displayName)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("add-server-provider-\(provider.rawValue)")
            }
        }
        if AppReleaseChannel.current.isBeta {
            SettingsSectionGroup {
                Button {
                    onSelect(.subsonic)
                } label: {
                    HStack(spacing: 16) {
                        ProviderBrandMark(provider: .subsonic, size: 40).accessibilityHidden(true)
                        Text(verbatim: ProviderKind.subsonic.displayName)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward").accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("add-server-provider-subsonic")
            }
        }
    }
}

#endif
