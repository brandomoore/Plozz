#if canImport(SwiftUI)
import CoreUI
import SwiftUI

public enum HomeContentNotice: Equatable, Sendable {
    case noServersConfigured
    case allServersSwitchedOff
    case allLibrariesHidden
    case noHomeRows

    var message: LocalizedStringResource {
        switch self {
        case .noServersConfigured:
            return LocalizedStringResource(
                "home.notice.noServers",
                defaultValue: "Add a media server in Settings to see your libraries here.",
                comment: "Shown on Home when no media server has been added to the device."
            )
        case .allServersSwitchedOff:
            return LocalizedStringResource(
                "home.notice.serversOff",
                defaultValue: "This profile has every server switched off, so its libraries aren't shown. Turn one back on in Settings › Libraries.",
                comment: "Shown on Home when the profile has disabled every server it could watch from."
            )
        case .allLibrariesHidden:
            return LocalizedStringResource(
                "home.notice.librariesHidden",
                defaultValue: "Every library is hidden from Home. Turn one back on in Settings › Libraries.",
                comment: "Shown on Home when the profile has hidden every library from the Home screen."
            )
        case .noHomeRows:
            return "No Home rows to show. Add rows in Settings > Screens & Navigation > Customize Home > Rows."
        }
    }
}

/// If all content is hidden, this may be the only focus target. Without one, tvOS remote navigation
/// cannot reach Settings to undo the change.
struct HomeContentNoticeView: View {
    let notice: HomeContentNotice
    let onReload: () -> Void

    var body: some View {
        VStack(spacing: 22) {
            PlozzEmptyStateView(notice.message)
            Button(
                LocalizedStringResource(
                    "home.notice.reload",
                    defaultValue: "Reload",
                    comment: "Button on the Home empty state that re-fetches content. Also the only focusable control there, so it is what keeps the screen navigable."
                ),
                action: onReload
            )
                .plozzActionButton(role: .secondary)
        }
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 44)
    }
}
#endif
