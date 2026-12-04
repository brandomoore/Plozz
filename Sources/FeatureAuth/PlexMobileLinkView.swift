#if os(iOS)
import CoreModels
import CoreUI
import FeatureAuthCore
import ProviderPlex
import SwiftUI

public struct PlexMobileLinkView: View {
    let viewModel: PlexAuthViewModel
    let isNavigationRoot: Bool
    let onCancel: () -> Void
    @State private var selectedServerIDs = Set<String>()
    @State private var showCancelConfirm = false

    public init(viewModel: PlexAuthViewModel, isNavigationRoot: Bool, onCancel: @escaping () -> Void) {
        self.viewModel = viewModel
        self.isNavigationRoot = isNavigationRoot
        self.onCancel = onCancel
    }

    public var body: some View {
        ServerOnboardingPage(
            provider: .plex,
            title: isChoosingServers ? Text("Choose your servers") : Text("Link your Plex account")
        ) {
            switch viewModel.phase {
            case .idle, .requesting:
                ProgressView("Requesting a Plex link code…")
                    .frame(maxWidth: .infinity)
            case let .awaitingLink(code, authorizationURL, expiresAt):
                MobileAccountLinkInstructions(
                    buttonTitle: "Open Plex to link", authorizationURL: authorizationURL, manualAddress: "plex.tv/link",
                    browserFailure: "Could not open the browser. Enter the code at plex.tv/link on another device.",
                    code: ServerConnectionCode(code: code, expiresAt: expiresAt, lifetime: viewModel.codeLifetime)
                )
            case .loadingServers:
                ProgressView("Loading your Plex servers…")
                    .frame(maxWidth: .infinity)
            case let .selectingServer(servers):
                PlexServerSelection(servers: servers, selected: $selectedServerIDs)
                Button {
                    viewModel.selectServers(servers.filter { selectedServerIDs.contains($0.id) })
                } label: {
                    Text("Continue").plozzPageActionLabel()
                }
                .plozzPageActionButton()
                .controlSize(.large)
                .disabled(selectedServerIDs.isEmpty)
                .accessibilityIdentifier("plex-servers-continue")
            case let .error(message):
                ContentUnavailableView {
                    Label("Unable to link Plex", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button {
                        selectedServerIDs.removeAll()
                        viewModel.retry()
                    } label: {
                        Text("Try Again").plozzPageActionLabel()
                    }
                    .plozzPageActionButton()
                    .controlSize(.large)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    if isChoosingServers { showCancelConfirm = true }
                    else { onCancel() }
                } label: {
                    if isNavigationRoot { Label("Cancel", systemImage: "xmark") }
                    else { Label("Back", systemImage: "chevron.backward").labelStyle(.iconOnly) }
                }
                .confirmationDialog("Start over?", isPresented: $showCancelConfirm, titleVisibility: .visible) {
                    Button("Start Over", role: .destructive, action: onCancel)
                    Button("Keep Going", role: .cancel) {}
                } message: {
                    Text("You'll go back to the start and no server will be added.")
                }
            }
        }
        .interactiveDismissDisabled(isChoosingServers)
        .task { viewModel.startIfNeeded() }
        .onDisappear { viewModel.cancel() }
    }

    private var isChoosingServers: Bool {
        if case .selectingServer = viewModel.phase { return true }
        return false
    }
}

private struct PlexServerSelection: View {
    let servers: [PlexServerCandidate]
    @Binding var selected: Set<String>

    var body: some View {
        SettingsSectionGroup {
            ForEach(servers) { server in
                Button {
                    if !selected.insert(server.id).inserted {
                        selected.remove(server.id)
                    }
                } label: {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: server.name).font(.headline)
                            Text(server.isOwned ? "Owned" : "Shared")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Image(systemName: selected.contains(server.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityAddTraits(selected.contains(server.id) ? .isSelected : [])
                .accessibilityIdentifier("plex-server-\(server.id)")
            }
        }
    }
}
#endif
