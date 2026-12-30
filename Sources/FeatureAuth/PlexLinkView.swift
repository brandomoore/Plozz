#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureAuthCore
import ProviderPlex

public struct PlexLinkView: View {
    @State private var viewModel: PlexAuthViewModel
    private let onCancel: () -> Void

    @FocusState private var focused: Control?
    private enum Control: Hashable { case cancel, retry, continueServers }

    @State private var selectedServerIDs = Set<String>()
    @State private var showCancelConfirm = false

    public init(
        viewModel: PlexAuthViewModel,
        onCancel: @escaping () -> Void
    ) {
        _viewModel = State(initialValue: viewModel)
        self.onCancel = onCancel
    }

    private func cancel() {
        viewModel.cancel()
        onCancel()
    }

    private func requestCancel() {
        if case .selectingServer = viewModel.phase {
            showCancelConfirm = true
        } else {
            cancel()
        }
    }

    public var body: some View {
        VStack(spacing: 24) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            controls
        }
        .padding(.horizontal, 60)
        .padding(.top, 60)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focused, .cancel)
        #if os(tvOS)
        .onExitCommand { requestCancel() }
        #endif
        .onAppear { viewModel.startIfNeeded() }
        .onDisappear { viewModel.cancel() }
        .confirmationDialog(
            "Start over?",
            isPresented: $showCancelConfirm,
            titleVisibility: .visible
        ) {
            Button("Start Over", role: .destructive) { cancel() }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text("You'll go back to the start and no server will be added.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch viewModel.phase {
        case .idle, .requesting:
            ProgressView("Requesting a code…")
                .font(.title2)

        case let .awaitingLink(code, authorizationURL, expiresAt):
            TVAccountLinkInstructions(authorizationURL: authorizationURL, address: "plex.tv/link",
                                      codePrompt: "Or enter a code at", tint: PlexBrand.gold, code: code) {
                LinkCodeExpiryCountdown(expiresAt: expiresAt, lifetime: viewModel.codeLifetime)
            }

        case .loadingServers:
            ProgressView("Finding your Plex servers…")
                .font(.title2)

        case let .selectingServer(servers):
            ServerList(servers: servers, selected: $selectedServerIDs)

        case let .error(message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.yellow)
                Text(message)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 900)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        if case let .selectingServer(servers) = viewModel.phase {
            VStack(spacing: 16) {
                Button {
                    viewModel.selectServers(servers.filter { selectedServerIDs.contains($0.id) })
                } label: {
                    Text("Continue").frame(minWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedServerIDs.isEmpty)
                .focused($focused, equals: .continueServers)

                Button(role: .cancel) {
                    requestCancel()
                } label: {
                    Text("Cancel").frame(minWidth: 260)
                }
                .focused($focused, equals: .cancel)
            }
        } else {
            HStack(spacing: 24) {
                Button(role: .cancel) {
                    requestCancel()
                } label: {
                    Text("Cancel").frame(minWidth: 200)
                }
                .focused($focused, equals: .cancel)

                if case .error = viewModel.phase {
                    Button {
                        selectedServerIDs.removeAll()
                        viewModel.retry()
                    } label: {
                        Text("Try Again").frame(minWidth: 200)
                    }
                    .buttonStyle(.borderedProminent)
                    .focused($focused, equals: .retry)
                }
            }
        }
    }

}

struct TVAccountLinkInstructions<Accessory: View>: View {
    @Environment(\.themePalette) private var palette
    let authorizationURL: URL
    let address: String
    let codePrompt: LocalizedStringKey
    let tint: Color
    let code: String
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 64) {
            VStack(spacing: 28) {
                Text("Scan with your phone").font(.title3).bold()
                    .fixedSize(horizontal: true, vertical: false)
                BrandQRCodeView(payload: authorizationURL.absoluteString, size: 460)
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 0) {
                Text(codePrompt).font(.title3).bold()
                Spacer(minLength: 0)
                VStack(spacing: 24) {
                    Text(verbatim: address)
                        .font(.system(size: 64, weight: .bold))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    HStack(spacing: 32) {
                        ConnectionCodeView(code, size: 96)
                        accessory()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius, style: .continuous)
                shape.fill(palette.cardSurface)
                    .overlay { shape.strokeBorder(palette.cardBorder.opacity(0.45), lineWidth: 1) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ServerList: View {
    let servers: [PlexServerCandidate]
    @Binding var selected: Set<String>

    var body: some View {
        VStack(spacing: 24) {
            Text("Choose your servers")
                .font(.title).bold()

            PlozzScrollCard {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(servers) { server in
                            Button {
                                toggle(server.id)
                            } label: {
                                ServerCheckRow(
                                    name: server.name,
                                    subtitle: server.isOwned ? "Owned" : "Shared",
                                    isSelected: selected.contains(server.id)
                                )
                            }
                            .buttonStyle(SettingsFocusButtonStyle())
                        }
                    }
                    .padding(.horizontal, 40)
                    .padding(.vertical, 28)
                }
            }
            .frame(maxWidth: 900, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
    }

    private func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }
}

private struct ServerCheckRow: View {
    let name: String
    let subtitle: String   // l10n:content — server description from plex.tv
    let isSelected: Bool

    @Environment(\.settingsRowIsFocused) private var focused
    @Environment(\.settingsRowFocusForeground) private var focusFg

    private var markColor: Color {
        if focused { return focusFg }
        return isSelected ? .accentColor : .secondary
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .settingsRowSecondary()
            }
            Spacer()
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(markColor)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

#endif
