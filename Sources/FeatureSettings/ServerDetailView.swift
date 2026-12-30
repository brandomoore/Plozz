#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

/// Isolates high-frequency scan progress observation from the server detail's
/// confirmation state and focus tree.
struct ShareLibraryStatusPanel: View {
    let account: Account?
    let onRescanShare: (String) -> Void

    @Environment(ShareScanStatusModel.self) private var shareScanStatus:
        ShareScanStatusModel?

    private var state: ShareScanState? {
        account.flatMap { shareScanStatus?.state(forShareID: $0.id) }
    }

    var body: some View {
        SettingsPanel(
            footer: "New files appear after the next scan."
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Library")
                    .font(.caption.weight(.semibold))
                    .plozzForeground(.secondary)
                HStack(spacing: 12) {
                    if let state, state.isBusy {
                        VStack(alignment: .leading, spacing: 10) {
                            Self.busyStatusText(state)
                                .monospacedDigit()
                                .plozzForeground(.secondary)
                            ShareScanProgressBar(fraction: state.fraction, height: 8)
                        }
                    } else {
                        Image(systemName: "checkmark.circle")
                            .plozzForeground(.secondary)
                        Text(Self.lastScannedText(state?.lastScanAt))
                            .plozzForeground(.secondary)
                    }
                    Spacer()
                }
                .font(.footnote)

                if let account {
                    Button {
                        onRescanShare(account.id)
                    } label: {
                        Label("Scan now", systemImage: "arrow.clockwise")
                    }
                    .disabled(state?.isBusy == true)
                }
            }
        }
    }

    /// One label plus, when there is one, a live count. The phase word comes from
    /// ``ShareScanState/phase`` rather than being re-derived here — this used to
    /// carry its own copy of the scanning/enriching rule and its own two strings,
    /// which is exactly how the two surfaces would drift. The phase and the
    /// detail's own copy words (`CoreUI.scanProgressDetailText`) are each real
    /// resources, so composing them with `Text` — not interpolating one into the
    /// other — keeps both independently translatable and the counts pluralizable,
    /// without the "%@ · %@" no-words-in-the-key trap.
    private static func busyStatusText(_ state: ShareScanState) -> Text {
        guard let phase = state.phase else { return Text(verbatim: "") }
        guard let detail = state.progressDetail else { return Text(phase) }
        return Text(phase) + Text(verbatim: " · ") + scanProgressDetailText(detail)
    }

    private static func lastScannedText(_ date: Date?) -> LocalizedStringResource {
        guard let date else { return "Not scanned yet" }
        let elapsed = Date().timeIntervalSince(date)
        if elapsed < 60 { return "Last scanned just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        // Interpolated, not concatenated: the relative phrase has to be able to
        // move within the sentence, and `+` produces an expression the extractor
        // cannot see at all.
        let relative = formatter.localizedString(for: date, relativeTo: Date())
        return "Last scanned \(relative)"
    }
}
#endif
