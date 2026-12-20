#if canImport(SwiftUI)
import CoreModels
#if os(macOS)
import SharedRendering
#else
import CoreUI
#endif
import MDBListService
import SwiftUI

package struct MDBListConsentSettings: View {
    let service: MDBListService
    let connection: String

    package init(service: MDBListService, connection: String) {
        self.service = service
        self.connection = connection
    }

    private var current: Bool { service.connectionID == connection && service.permitsTracking() }

    package var body: some View {
        MDBListWatchlistSettings(isEnabled: Binding(
            get: { service.isWatchlistEnabled },
            set: { if current { service.setWatchlistEnabled($0) } }
        ))
        SettingsSectionGroup {
            Toggle("Track playback", isOn: Binding(
                get: { service.isTrackingEnabled },
                set: { if current { service.setTrackingEnabled($0) } }
            ))
            .settingsSearchAnchor("tracker-enabled-mdblist")
            .accessibilityIdentifier("mdblist.enabled")
        } footer: {
            Text("Send progress and watched or unwatched changes to MDBList. Plozz marks movies and episodes watched at 90%. Turn this off if a server plugin already reports playback.")
        }
    }
}

public struct MDBListWatchlistSettings: View {
    @Binding var isEnabled: Bool
    @State private var confirming = false

    public init(isEnabled: Binding<Bool>) { _isEnabled = isEnabled }

    public var body: some View {
        SettingsSectionGroup {
            Toggle("Sync watchlist", isOn: Binding(
                get: { isEnabled },
                set: { enabled in
                    if enabled { confirming = true }
                    else { isEnabled = false }
                }
            ))
            .settingsSearchAnchor("mdblist-watchlist")
            .accessibilityIdentifier("mdblist.watchlist")
        } footer: {
            Text("Changes in Plozz and MDBList update both watchlists.")
        }
        .alert("Sync watchlist?", isPresented: $confirming) {
            Button("Enable sync") { isEnabled = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All titles you’ve added to your watchlist in Plozz will sync with MDBList.")
        }
    }
}

package struct MDBListRefreshSettings: View {
    let service: MDBListService
    let connection: String
    @State private var refresh = MDBListCatalogOperation()

    package init(service: MDBListService, connection: String) {
        self.service = service
        self.connection = connection
    }

    package var body: some View {
        SettingsSectionGroup {
            Button("Refresh lists") {
                refresh.run(service, connection: connection) { client in
                    try await client.refreshLists()
                    guard service.connectionID == connection, service.permitsTracking() else { throw CancellationError() }
                    await service.expirePublicLists()
                } apply: { _ in
                    NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
                }
            }
            .settingsActionRow()
            .settingsSearchAnchor("mdblist-refresh")
            .accessibilityIdentifier("mdblist.refresh")
            .disabled(refresh.running)
            MDBListCatalogStatus(operation: refresh)
        } footer: {
            Text("Home refreshes lists every 12 hours.")
        }
        .onDisappear { refresh.cancel() }
    }
}
#endif
