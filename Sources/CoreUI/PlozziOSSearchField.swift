#if os(iOS)
import SwiftUI

package struct PlozziOSSearchField: View {
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var query: String
    @FocusState.Binding private var isFocused: Bool
    private let prompt: Text
    private let label: Text
    private let showsGlass: Bool

    package init(
        _ prompt: Text, query: Binding<String>, isFocused: FocusState<Bool>.Binding,
        label: Text? = nil, showsGlass: Bool
    ) {
        self.prompt = prompt
        self.label = label ?? prompt
        _query = query
        _isFocused = isFocused
        self.showsGlass = showsGlass
    }

    package var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .plozzForeground(.secondary)
                .accessibilityHidden(true)
            TextField(text: $query, prompt: prompt.foregroundColor(palette.secondaryText)) { label }
                .focused($isFocused)
                .textFieldStyle(.plain)
                .foregroundStyle(palette.primaryText)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel(label)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .plozzForeground(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background { fieldBackground }
        .contentShape(Capsule())
        .onTapGesture { isFocused = true }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var fieldBackground: some View {
        let flat = Color.clear.settingsGroupSurface(in: Capsule())
        if #available(iOS 26.0, *), !reduceTransparency {
            // Keep both surfaces mounted; replacing the field on focus loses
            // its first responder and can interrupt typing.
            ZStack {
                flat.animation(surfaceTransition) { $0.opacity(showsGlass ? 0 : 1) }
                Color.clear
                    .glassEffect(.regular, in: Capsule())
                    .animation(surfaceTransition) { $0.opacity(showsGlass ? 1 : 0) }
            }
        } else {
            flat
        }
    }

    private var surfaceTransition: Animation? { reduceMotion ? nil : .smooth(duration: 0.4) }
}
#endif
