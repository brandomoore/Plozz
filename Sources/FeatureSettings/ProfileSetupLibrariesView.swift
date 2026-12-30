#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

/// Adding a user can recreate the Libraries view during authentication. Keep the path in the outer
/// flow to preserve the selected identity page.
public final class ProfileSetupNavigationState: ObservableObject {
    @Published var path: [SettingsRoute] = []

    public init() {}
}

public struct ProfileSetupLibrariesView: View {
    private let scope: ProfileLibrariesScope
    private let onDone: () -> Void
    private let onBack: (() -> Void)?
    private let onClose: (() -> Void)?
    @ObservedObject private var navigationState: ProfileSetupNavigationState

    public init(
        scope: ProfileLibrariesScope,
        navigationState: ProfileSetupNavigationState = ProfileSetupNavigationState(),
        onBack: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onDone: @escaping () -> Void
    ) {
        self.scope = scope
        self.navigationState = navigationState
        self.onBack = onBack
        self.onClose = onClose
        self.onDone = onDone
    }

    @Environment(\.themePalette) private var palette
    public var body: some View {
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()
            NavigationStack(path: $navigationState.path) {
                VStack(spacing: 0) {
                    MyLibrariesDetailView(scope: scope)
                    doneBar
                }
                #if os(tvOS)
                .onExitCommand(perform: onBack)
                #endif
                .navigationDestination(for: SettingsRoute.self) { route in
                    switch route {
                    case let .plexUser(accountID):
                        PlexLinkedUserDetailView(scope: scope, accountID: accountID)
                    case let .serverUser(serverKey):
                        ServerUserDetailView(scope: scope, serverKey: serverKey)
                    default:
                        EmptyView()
                    }
                }
            }
            .background(Color.clear)
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
    }

    private var doneBar: some View {
        HStack {
            Spacer()
            if let onBack {
                Button("Back", action: onBack).plozzActionButton(role: .secondary)
            }
            Button(action: onDone) {
                Text("Continue")
            }
            .plozzActionButton()
            if let onClose {
                Button("Close", action: onClose).plozzActionButton(role: .secondary)
            }
            Spacer()
        }
        .padding(.vertical, 24)
        .tvOSFocusSection()
    }
}
#endif
