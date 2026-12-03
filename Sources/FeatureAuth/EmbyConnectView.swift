import CoreModels
import CoreUI
import FeatureAuthCore
import SwiftUI

public struct EmbyConnectView: View {
    @State private var model: EmbyConnectModel
    @Environment(\.themePalette) private var palette
    @FocusState private var focus: Focus?
    private enum Focus: Hashable { case server(String), retry, back }
    let showsCancelButton: Bool
    let onCancel: () -> Void

    public init(service: EmbyConnectService, existingAccount: Account? = nil,
                showsCancelButton: Bool = true,
                onAuthenticated: @escaping (UserSession) throws -> Void, onCancel: @escaping () -> Void) {
        _model = State(initialValue: EmbyConnectModel(service: service, existingAccount: existingAccount,
                                                     onAuthenticated: onAuthenticated))
        self.onCancel = onCancel
        self.showsCancelButton = showsCancelButton
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                ProviderBrandMark(provider: .emby, size: 72).accessibilityHidden(true)
                OnboardingHeader(Text(verbatim: "Emby Connect"))
                switch model.phase {
                case .loading:
                    ProgressView("Connecting…")
                case let .waiting(code):
                    #if os(tvOS)
                    BrandQRCodeView(payload: EmbyConnectService.approvalURL.absoluteString, size: 260)
                        .accessibilityHidden(true)
                    #endif
                    Text("Enter this code at emby.media/pin.")
                    #if os(iOS)
                    ConnectionCodeView(code).textSelection(.enabled)
                    Link("Open Emby Connect", destination: EmbyConnectService.approvalURL)
                        .plozzPageActionButton()
                    #else
                    ConnectionCodeView(code)
                    #endif
                case let .servers(servers):
                    if servers.isEmpty {
                        Text("No servers are linked to this Emby Connect account.")
                        Button("Try Again") { model.retry() }
                            .focused($focus, equals: .retry)
                    } else {
                        Text("Choose a server").font(.headline)
                        SettingsSectionGroup {
                            ForEach(servers) { server in
                                Button { model.select(server.id) } label: {
                                    if let address = server.address {
                                        ServerDiscoveryRow(name: Text(verbatim: server.name), address: address) {
                                            ProviderBrandMark(provider: .emby, size: 32)
                                        }
                                    } else {
                                        Text(verbatim: server.name)
                                    }
                                }
                                .accessibilityIdentifier("emby-connect-server-\(server.id)")
                                .focused($focus, equals: .server(server.id))
                            }
                        }
                    }
                case let .failed(message):
                    Text(message)
                    Button("Try Again") { model.retry() }
                        .focused($focus, equals: .retry)
                }
                if showsCancelButton {
                    Button("Back", action: cancel)
                        .focused($focus, equals: .back)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 720)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .tint(palette.accent)
        #if os(tvOS)
        .defaultFocus($focus, preferredFocus)
        .onChange(of: preferredFocus) { _, target in focus = target }
        .onExitCommand(perform: cancel)
        #endif
        .onAppear { model.start() }
        .onDisappear { model.cancel() }
    }

    private var preferredFocus: Focus {
        switch model.phase {
        case let .servers(choices): choices.first.map { .server($0.id) } ?? .retry
        case .failed: .retry
        default: .back
        }
    }

    private func cancel() {
        model.cancel()
        onCancel()
    }
}
