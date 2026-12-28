#if os(iOS)
import DownloadRuntime
import SwiftUI

public typealias PlozziOSDownloadNotificationBridge = DownloadNotificationBridge
typealias PlozziOSDownloadNotificationDelegate = DownloadNotificationDelegate
typealias PlozziOSDownloadNotificationTarget = DownloadNotificationTarget
typealias PlozziOSDownloadNotificationDestination = DownloadNotificationDestination
typealias PlozziOSDownloadNotificationNavigation = DownloadNotificationNavigation

struct PlozziOSDownloadNotificationRouting: ViewModifier {
    @Bindable var navigation: PlozziOSDownloadNotificationNavigation
    let context: PlozziOSDownloadNotificationNavigation.Context
    let preparePresentation: () -> Void
    let selectProfile: (String) -> Void
    let resolve: (PlozziOSDownloadNotificationTarget) -> PlozziOSDownloadNotificationDestination

    func body(content: Content) -> some View {
        content
            .onChange(of: navigation.pending?.id, initial: true) { _, _ in
                preparePresentation()
            }
            .onChange(of: context, initial: true) { _, _ in
                navigation.advance(context: context, selectProfile: selectProfile, resolve: resolve)
            }
            .alert("Downloads Unavailable", isPresented: $navigation.profileUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("This profile is no longer available.")
            }
    }
}
#endif
