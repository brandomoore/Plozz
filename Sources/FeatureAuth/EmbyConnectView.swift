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
        page
            .onAppear { model.start() }
            .onDisappear { model.cancel() }
    }

    @ViewBuilder
    private var page: some View {
        #if os(iOS)
        ServerOnboardingPage(provider: .emby, title: title) {
            phaseContent
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsCancelButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel, action: cancel)
                }
            }
        }
        #else
        VStack(spacing: 24) {
            if case .waiting = model.phase {
                phaseContent.frame(maxHeight: .infinity)
            } else {
                serverPage
            }
            if showsCancelButton {
                Button(action: cancel) { Text("Back").frame(minWidth: 200) }
                    .focused($focus, equals: .back)
            }
        }
        .padding(.horizontal, 60)
        .padding(.top, 60)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(palette.accent)
        #if os(tvOS)
        .defaultFocus($focus, preferredFocus)
        .onChange(of: preferredFocus) { _, target in focus = target }
        .onExitCommand(perform: cancel)
        #endif
        #endif
    }

    private var title: Text {
        if case let .servers(choices) = model.phase, !choices.isEmpty { return Text("Choose a server") }
        return Text("Link your Emby account")
    }

    private var serverPage: some View {
        ScrollView {
            VStack(spacing: 24) {
                ProviderBrandMark(provider: .emby, size: 72).accessibilityHidden(true)
                OnboardingHeader(title)
                phaseContent
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 720)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var phaseContent: some View {
        switch model.phase {
        case .loading:
            ProgressView("Connecting…")
        case let .waiting(code):
            #if os(iOS)
            MobileAccountLinkInstructions(
                buttonTitle: "Open Emby Connect", authorizationURL: EmbyConnectService.approvalURL,
                manualAddress: "emby.media/pin", codePrompt: "Enter this code at",
                browserFailure: "Could not open the browser. Enter the code at emby.media/pin on another device.",
                code: ServerConnectionCode(code: code)
            )
            #else
            TVAccountLinkInstructions(authorizationURL: EmbyConnectService.approvalURL,
                                      address: "emby.media/pin", codePrompt: "Enter this code at",
                                      tint: palette.primaryText, code: code) { EmptyView() }
            #endif
        case let .servers(servers):
            if servers.isEmpty {
                Text("No servers are linked to this Emby Connect account.")
                retry
            } else {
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
            retry
        }
    }

    private var retry: some View {
        Button("Try Again") { model.retry() }
            .focused($focus, equals: .retry)
        #if os(iOS)
            .plozzPageActionButton()
            .controlSize(.large)
        #endif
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
