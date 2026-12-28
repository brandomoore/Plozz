import SwiftUI
import CoreModels
import CoreUI
import FeatureAuthCore

/// Keeps account linking inside the unresolved profile gate, not behind it in Settings.
public struct PlexAccountRecoveryView: View {
    private let name: String
    private let message: LocalizedStringResource
    private let signIn: PlexAuthViewModel?
    private let onSignIn: () -> Void
    private let onRetry: () -> Void
    private let onCancel: () -> Void
    private let onCancelSignIn: () -> Void

    public init(
        name: String,
        message: LocalizedStringResource,
        signIn: PlexAuthViewModel?,
        onSignIn: @escaping () -> Void,
        onRetry: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onCancelSignIn: @escaping () -> Void
    ) {
        self.name = name
        self.message = message
        self.signIn = signIn
        self.onSignIn = onSignIn
        self.onRetry = onRetry
        self.onCancel = onCancel
        self.onCancelSignIn = onCancelSignIn
    }

    public var body: some View {
        if let signIn {
            PlexAccountLinkView(viewModel: signIn, isNavigationRoot: false, onCancel: onCancelSignIn)
        } else {
            AccountRecoveryScreen(
                provider: .plex, name: name, message: message,
                onSignIn: onSignIn, onRetry: onRetry, onCancel: onCancel
            )
            .accessibilityIdentifier("plex-account-recovery")
        }
    }
}

public struct PlexAccountLinkView: View {
    let viewModel: PlexAuthViewModel
    let isNavigationRoot: Bool
    let onCancel: () -> Void

    public init(viewModel: PlexAuthViewModel, isNavigationRoot: Bool = true, onCancel: @escaping () -> Void) {
        self.viewModel = viewModel
        self.isNavigationRoot = isNavigationRoot
        self.onCancel = onCancel
    }

    public var body: some View {
        #if os(iOS)
        NavigationStack {
            PlexMobileLinkView(viewModel: viewModel, isNavigationRoot: isNavigationRoot, onCancel: onCancel)
        }
        #else
        PlexLinkView(viewModel: viewModel, onCancel: onCancel)
        #endif
    }
}
