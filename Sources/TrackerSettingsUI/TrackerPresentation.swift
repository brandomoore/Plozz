import AniListService
import CoreModels
import LastFmService
import MALService
import MDBListService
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
}

#if os(macOS)
package struct TrackerMark: View {
    let page: SettingsSearchPage
    let size: CGFloat
    private static let marks: [SettingsSearchPage: NSImage] = {
        var images: [SettingsSearchPage: NSImage] = [:]
        for page in SettingsSearchPage.trackerPages(weTrakr: true, music: true) {
            if let url = Bundle.module.url(forResource: "Tracker-\(page.rawValue)", withExtension: "png") {
                images[page] = NSImage(byReferencing: url)
            }
        }
        return images
    }()

    package init(page: SettingsSearchPage, size: CGFloat) {
        self.page = page
        self.size = size
    }

    package var body: some View {
        Group {
            if let mark = Self.marks[page] {
                Image(nsImage: mark)
                    .renderingMode(.original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .background {
                        // Simkl's touch icon cuts the S out of its dark tile.
                        if page == .simkl { Color.white.padding(size * 0.1) }
                    }
            } else {
                Image(systemName: "link").resizable().scaledToFit().padding(size * 0.23)
            }
        }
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
        case .mdbList: .init(mdbList.phase)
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

    package init(_ phase: MDBListConnectionPhase) {
        self = switch phase {
        case .unknown, .savingConnection: .loading
        case .unavailable: .unavailable
        case .disconnected: .disconnected
        case .connecting, .authorizing: .connecting
        case let .connected(name): .connected(name)
        case let .error(message), let .syncError(message, _): .error(message)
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
