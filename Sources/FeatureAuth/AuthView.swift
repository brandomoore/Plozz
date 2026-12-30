#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import FeatureAuthCore

public struct AuthView: View {
    private let server: MediaServer
    private let deviceID: String
    private let onAuthenticated: (UserSession) throws -> Void
    private let onEmbySetup: ((UserSession, String) -> Void)?
    private let verificationOnly: Bool
    private let onCancel: () -> Void

    @State private var showingPasswordSignIn = false

    public init(
        server: MediaServer,
        deviceID: String,
        verificationOnly: Bool = false,
        onEmbySetup: ((UserSession, String) -> Void)? = nil,
        onAuthenticated: @escaping (UserSession) throws -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.server = server
        self.deviceID = deviceID
        self.verificationOnly = verificationOnly
        self.onEmbySetup = verificationOnly ? nil : onEmbySetup
        self.onAuthenticated = onAuthenticated
        self.onCancel = onCancel
    }


    public var body: some View {
        if server.provider == .silo {
            SiloSignInView(
                server: server, deviceID: deviceID, verificationOnly: verificationOnly,
                onAuthenticated: onAuthenticated, onCancel: onCancel
            )
        } else if server.provider == .emby {
            PasswordSignInView(
                viewModel: PasswordSignInViewModel(
                    service: PasswordSignInService(server: server, deviceID: deviceID),
                    onEmbySetup: onEmbySetup,
                    onAuthenticated: onAuthenticated
                ),
                serverName: server.name,
                providerName: server.provider.displayName,
                onBack: onCancel
            )
        } else {
            Group {
                if showingPasswordSignIn {
                    PasswordSignInView(
                        viewModel: PasswordSignInViewModel(
                            service: PasswordSignInService(server: server, deviceID: deviceID),
                            onAuthenticated: onAuthenticated
                        ),
                        serverName: server.name,
                        providerName: server.provider.displayName,
                        onBack: { showingPasswordSignIn = false }
                    )
                } else {
                    QuickConnectView(
                        viewModel: QuickConnectViewModel(
                            service: QuickConnectService(server: server, deviceID: deviceID),
                            onAuthenticated: onAuthenticated
                        ),
                        serverName: server.name,
                        onCancel: onCancel,
                        secondaryAction: .init(title: "Sign in with username & password") {
                            showingPasswordSignIn = true
                        }
                    )
                }
            }
        }
    }
}

#endif
