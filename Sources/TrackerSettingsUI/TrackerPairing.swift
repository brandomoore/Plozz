import Foundation
import SharedRendering
import SwiftUI
#if !os(macOS)
import CoreUI
#endif

package enum TrackerPairingLink {
    package static func activationURL(verificationURL: String, code: String) -> String {
        guard var components = URLComponents(string: verificationURL) else { return verificationURL }
        let host = components.host?.lowercased()
        if host == "simkl.com", components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "pin" {
            components.path = "/pin/\(code)"
        } else {
            // Trakt drops `code` during sign-in and needs `user_code`, while WeTrakr
            // requires `code`.
            let isTrakt = host == "auth.trakt.tv" || host == "trakt.tv"
            let parameter = isTrakt ? "user_code" : "code"
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "code" || $0.name == parameter }
            items.append(.init(name: parameter, value: code))
            components.queryItems = items
        }
        return components.url?.absoluteString ?? verificationURL
    }
}

package struct TrackerExpiryCountdown: View {
    let expiresAt: Date
    let lifetime: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    package init(expiresAt: Date, lifetime: TimeInterval) {
        self.expiresAt = expiresAt
        self.lifetime = lifetime
    }

    package var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, expiresAt.timeIntervalSince(context.date))
            let fraction = lifetime > 0 ? min(1, remaining / lifetime) : 0
            let tint: Color = remaining <= 30 ? .orange : .accentColor
            let total = Int(min(remaining, 86_400).rounded(.up))
            let clock = String(format: "%d:%02d", total / 60, total % 60)
            #if os(macOS)
            let width: CGFloat = 3
            #else
            let width: CGFloat = 6
            #endif
            ZStack {
                Circle().stroke(tint.opacity(0.18), lineWidth: width)
                Circle().trim(from: 0, to: fraction)
                    .stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(verbatim: clock)
                    #if os(macOS)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    #else
                    .font(PlozzTypography.countdown(size: 20))
                    #endif
                    .foregroundStyle(tint)
                    .contentTransition(.numericText())
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: tint)
            .accessibilityLabel("Code expires in \(clock)")
        }
    }
}

#if os(macOS)
struct MacTrackerPairing: View {
    let url: String
    let action: LocalizedStringResource
    var code: String?
    var expiresAt: Date?
    var lifetime: TimeInterval?
    var cancel: (() -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.themePalette) private var palette
    @State private var browserFailed = false

    var body: some View {
        HStack(spacing: 24) {
            QRCodeView(url)
                .frame(width: 128, height: 128)
                .padding(12)
                .background(.white, in: CardGeometry.card)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("QR code")
                .accessibilityAddTraits(.isImage)
            VStack(alignment: .leading, spacing: 12) {
                if let code {
                    Text(verbatim: code)
                        .font(.title.bold().monospaced())
                        .tracking(3).lineLimit(1).minimumScaleFactor(0.65)
                        .textSelection(.enabled).speechSpellsOutCharacters()
                }
                if let expiresAt {
                    HStack(spacing: 8) {
                        if let lifetime {
                            TrackerExpiryCountdown(expiresAt: expiresAt, lifetime: lifetime)
                                .frame(width: 40, height: 40)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        Text("Waiting for approval…").foregroundStyle(.secondary)
                    }
                }
                if browserFailed {
                    Text("Couldn’t open the browser. Scan the code with your phone.").foregroundStyle(.secondary)
                } else {
                    Text("Scan with your phone or open in your browser.").fixedSize(horizontal: false, vertical: true)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { actions }.fixedSize()
                    VStack(alignment: .leading) { actions }
                }
            }
        }
        .padding(8)
    }

    @ViewBuilder private var actions: some View {
        Button {
            guard let destination = URL(string: url) else { browserFailed = true; return }
            openURL(destination) { browserFailed = !$0 }
        } label: {
            Label { Text(action) } icon: { Image(systemName: "safari") }
        }
        .buttonStyle(.borderedProminent).tint(palette.accent)
        if let cancel { Button("Cancel", role: .cancel, action: cancel) }
    }
}
#endif
