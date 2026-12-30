#if canImport(SwiftUI)
import CoreModels
import SwiftUI
#if os(tvOS)
import UIKit
#endif
#if os(tvOS)
#endif

/// Uses the root's existing watchlist/status toast, without adding another host
/// or focus target. A completed jump can only dismiss its own status generation.
public struct LibraryAlphabetFeedback: View {
    @Environment(\.transientStatusPresenter) private var presenter
    @State private var presentedGeneration: UInt64?
    let letter: String?
    let message: LocalizedStringResource?

    public init(letter: String?, message: LocalizedStringResource?) {
        self.letter = letter
        self.message = message
    }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: feedback, initial: true) { _, _ in update() }
            .onDisappear { dismissOwnedStatus() }
    }

    private var feedback: TransientStatusMessage? {
        if let message {
            return .init(icon: "exclamationmark.circle", text: message)
        }
        guard let letter else { return nil }
        return .init(icon: "magnifyingglass", text: "Jumping to \(letter)…", isProgress: true)
    }

    private func update() {
        dismissOwnedStatus()
        guard let feedback else { return }
        let generation = presenter?.present(
            icon: feedback.icon, text: feedback.text, isProgress: feedback.isProgress)
        if feedback.isProgress { presentedGeneration = generation }
    }

    private func dismissOwnedStatus() {
        if let presentedGeneration {
            presenter?.dismiss(expectedGeneration: presentedGeneration)
            self.presentedGeneration = nil
        }
    }
}
#endif
