import CoreModels
import SwiftUI

package enum SetupSourceChoice: Hashable {
    case provider(ProviderKind)
    case options

    package var accessibilityIdentifier: String {
        switch self {
        case .provider(let provider): "add-server-provider-\(provider.rawValue)"
        case .options: "setup-options"
        }
    }

    package static func rows(includeSubsonic: Bool, includeOptions: Bool) -> [Self] {
        var rows = [ProviderKind.jellyfin, .plex, .emby, .silo, .mediaShare, .iptv].map(Self.provider)
        if includeSubsonic { rows.append(.provider(.subsonic)) }
        if includeOptions { rows.append(.options) }
        return rows
    }
}

package struct SetupOptionsMark: View {
    let size: CGFloat

    package init(size: CGFloat) { self.size = size }

    package var body: some View {
        Image(systemName: "slider.horizontal.3")
            .resizable()
            .scaledToFit()
            .padding(size * 0.26)
            .frame(width: size, height: size)
            .background(.primary.opacity(0.1), in: Circle())
            .accessibilityHidden(true)
    }
}
