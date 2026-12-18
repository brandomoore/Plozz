import AniListService
import CoreModels
import LastFmService
import MALService
import PublicMetaDBService
import SimklService
import SwiftUI
import TrackerRuntime
import TraktService
import WetrakrService
#if os(macOS)
import AppKit
#endif

extension SettingsSearchPage {
    package var trackerDescription: LocalizedStringResource? {
        switch self {
        case .trakt: "Report movie and episode playback to Trakt."
        case .simkl: "Report movie and episode playback to Simkl."
        case .wetrakr: "Report movie and episode playback to WeTrakr."
        case .publicMetaDB: "Report movie and episode playback to PublicMetaDB."
        case .anilist: "Track the anime you watch on AniList."
        case .myanimelist: "Track the anime you watch on MyAnimeList."
        case .lastfm: "Report the music you play to Last.fm."
        default: nil
        }
    }

    #if os(macOS)
    package var trackerTint: Color {
        switch self {
        case .trakt, .lastfm: .red
        case .simkl: .blue
        case .anilist: .cyan
        case .myanimelist: .indigo
        case .wetrakr: .primary
        default: .teal
        }
    }
    #endif
}

#if os(macOS)
/// Transparent marks from docs/assets/integrations (see provenance.json).
/// A service without bundled artwork uses a symbol, not an invented logo.
package struct TrackerMark: View {
    let page: SettingsSearchPage
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    package init(page: SettingsSearchPage, size: CGFloat) {
        self.page = page
        self.size = size
    }

    package var body: some View {
        let name = "Tracker-\(page.rawValue)"
        let tint = page.trackerTint
        Circle()
            .fill(tint.opacity(scheme == .dark ? 0.19 : 0.11))
            .overlay {
                if let mark = Bundle.module.image(forResource: name) {
                    Image(nsImage: mark)
                        .renderingMode(.template).resizable().scaledToFit()
                        .padding(size * (page == .trakt || page == .simkl ? 0.21 : 0.15))
                } else {
                    Image(systemName: page == .publicMetaDB ? "cylinder.fill" : "link")
                        .resizable().scaledToFit().padding(size * 0.23)
                }
            }
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
#endif

extension TrackerServices {
    package func rowPhase(for page: SettingsSearchPage) -> TrackerRowPhase {
        switch page {
        case .trakt: .init(trakt.phase)
        case .simkl: .init(simkl.phase)
        case .wetrakr: .init(wetrakr.phase)
        case .anilist: .init(anilist.phase)
        case .myanimelist: .init(mal.phase)
        case .lastfm: lastfm.map { .init($0.phase) } ?? .unavailable
        case .publicMetaDB: .init(publicMetaDB.phase)
        default: .unavailable
        }
    }
}

package enum TrackerRowPhase: Equatable {
    case loading, unavailable, disconnected, connecting
    case connected(String)
    case error(LocalizedStringResource?)

    package var summary: Text {
        switch self {
        case .loading: Text("Checking status…")
        case .unavailable: Text("Unavailable")
        case .disconnected: Text("Not connected")
        case .connecting: Text("Connecting…")
        case let .connected(username): username.isEmpty ? Text("Connected") : Text(verbatim: username)
        case .error: Text("Needs attention")
        }
    }

    init(_ phase: PublicMetaDBService.Phase) {
        self = switch phase {
        case .disconnected: .disconnected
        case .connecting: .connecting
        case .connected: .connected("")
        case .failed, .pairingFailed, .credentialChangeFailed: .error(nil)
        }
    }

    package init(_ phase: TraktConnectionPhase) {
        self = switch phase {
        case .unknown, .savingConnection: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .connecting, .authorizing: .connecting
        case let .connected(name): .connected(name)
        case .error(let message): .error(message)
        case .syncError(let message, _): .error(message)
        }
    }

    package init(_ phase: SimklConnectionPhase) {
        self = switch phase {
        case .unknown: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .connecting: .connecting
        case let .connected(name): .connected(name)
        case .error(let message): .error(message)
        }
    }

    package init(_ phase: WetrakrConnectionPhase) {
        self = switch phase {
        case .unknown, .savingConnection: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .connecting, .authorizing: .connecting
        case let .connected(name): .connected(name)
        case let .error(message), let .syncError(message, _): .error(message)
        }
    }

    package init(_ phase: AniListConnectionPhase) {
        self = switch phase {
        case .unknown: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .awaitingToken: .connecting
        case let .connected(name): .connected(name)
        case .error(let message): .error(message)
        }
    }

    package init(_ phase: MALConnectionPhase) {
        self = switch phase {
        case .unknown: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .awaitingAuthorizationCode: .connecting
        case let .connected(name): .connected(name)
        case .error(let message): .error(message)
        }
    }

    package init(_ phase: LastFmConnectionPhase) {
        self = switch phase {
        case .unknown: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .connecting: .connecting
        case let .connected(name): .connected(name)
        case .error(let message): .error(message)
        }
    }
}
