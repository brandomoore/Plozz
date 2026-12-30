#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct ContentStateView<Value: Sendable, Content: View>: View {
    private let state: LoadState<Value>
    private let onRetry: () -> Void
    private let content: (Value) -> Content
    private let emptyMessage: LocalizedStringResource
    private let errorMessage: LocalizedStringResource?
    private let errorServers: [MediaServer]
    private let errorReport: PlaybackDiagnosticReport?
    private let loadingContent: (() -> AnyView)?

    public init(
        state: LoadState<Value>,
        emptyMessage: LocalizedStringResource = "Nothing here yet.",
        errorMessage: LocalizedStringResource? = nil,
        errorServers: [MediaServer] = [],
        errorReport: PlaybackDiagnosticReport? = nil,
        onRetry: @escaping () -> Void,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.state = state
        self.emptyMessage = emptyMessage
        self.errorMessage = errorMessage
        self.errorServers = errorServers
        self.errorReport = errorReport
        self.onRetry = onRetry
        self.content = content
        self.loadingContent = nil
    }

    public init<Loading: View>(
        state: LoadState<Value>,
        emptyMessage: LocalizedStringResource = "Nothing here yet.",
        errorMessage: LocalizedStringResource? = nil,
        errorServers: [MediaServer] = [],
        errorReport: PlaybackDiagnosticReport? = nil,
        onRetry: @escaping () -> Void,
        @ViewBuilder loadingContent: @escaping () -> Loading,
        @ViewBuilder content: @escaping (Value) -> Content
    ) {
        self.state = state
        self.emptyMessage = emptyMessage
        self.errorMessage = errorMessage
        self.errorServers = errorServers
        self.errorReport = errorReport
        self.onRetry = onRetry
        self.content = content
        self.loadingContent = { AnyView(loadingContent()) }
    }

    public var body: some View {
        switch state {
        case .idle, .loading:
            Group {
                if let loadingContent {
                    loadingContent()
                } else {
                    LoadingMessagesView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationEntryFocus(.pending)

        case let .loaded(value):
            content(value)

        case .empty:
            messageView(
                icon: "tray",
                title: emptyMessage,
                showRetry: true
            )

        case let .failed(error):
            messageView(
                icon: error == .serverUnreachable ? "wifi.slash" : "exclamationmark.triangle",
                title: errorMessage ?? error.userMessage,
                showRetry: true,
                error: error,
                servers: errorServers,
                report: errorReport
            )
        }
    }

    private func messageView(
        icon: String, title: LocalizedStringResource, showRetry: Bool,
        error: AppError? = nil,
        servers: [MediaServer] = [],
        report: PlaybackDiagnosticReport? = nil
    ) -> some View {
        VStack(spacing: 24) {
            Image(systemName: icon)
                .font(.system(size: 72))
                .plozzForeground(.secondary)
            ForEach(servers, id: \.self) { server in
                ServerIdentityChip(server: server)
            }
            Text(title)
                .font(.title2)
                .multilineTextAlignment(.center)
                .plozzForeground(.secondary)
                .frame(maxWidth: 800)
            if showRetry {
                if let error { ProfileUnlockButton(error).plozzActionButton() }
                if let report {
                    ContentFailureActions(report: report, onRetry: onRetry)
                } else {
                    Button("Try Again", action: onRetry)
                        .plozzActionButton()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .navigationEntryFocus(.fallback)
    }
}

public struct ContentFailureActions: View {
    private let report: PlaybackDiagnosticReport?
    private let onRetry: () -> Void
    @State private var showsDetails = false

    public init(report: PlaybackDiagnosticReport?, onRetry: @escaping () -> Void) {
        self.report = report
        self.onRetry = onRetry
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { actions }
            VStack(alignment: .leading, spacing: 12) { actions }
        }
        .fixedSize(horizontal: false, vertical: true)
        .plozzSheet(isPresented: $showsDetails) {
            if let report { PlaybackDiagnosticDetailsSheet(report: report, onRetry: onRetry) }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if report != nil {
            Button("Details", systemImage: "info.circle") { showsDetails = true }
                .plozzActionButton(role: .secondary)
                .fixedSize(horizontal: true, vertical: true)
                .accessibilityIdentifier("content-failure-details")
        }
        Button("Try Again", action: onRetry)
            .plozzActionButton()
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityIdentifier("content-failure-retry")
    }
}

#endif
