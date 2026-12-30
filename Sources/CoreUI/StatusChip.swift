#if canImport(SwiftUI)
import SwiftUI

public struct StatusChip: View {
    private let text: String
    private let tint: Color

    public init(_ text: String, tint: Color = .green) {
        self.text = text
        self.tint = tint
    }

    @Environment(\.colorScheme) private var colorScheme

    public var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.5)
            .foregroundStyle(foreground)
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous).fill(fill)
            )
            .overlay(
                Capsule(style: .continuous).strokeBorder(tint.opacity(colorScheme == .dark ? 0.35 : 0.25), lineWidth: 1)
            )
            .fixedSize()
    }

    private var fill: Color {
        tint.opacity(colorScheme == .dark ? 0.22 : 0.16)
    }

    private var foreground: Color {
        colorScheme == .dark ? tint : tint.opacity(0.9)
    }
}

#Preview {
    HStack(spacing: 12) {
        StatusChip("Active")
        StatusChip("Default", tint: .blue)
        StatusChip("New", tint: .orange)
    }
    .padding()
}
#endif
