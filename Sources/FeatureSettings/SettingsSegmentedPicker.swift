#if canImport(SwiftUI)
import SwiftUI
import CoreUI

struct SettingsSegmentedPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> LocalizedStringResource
    var onFocusedOptionChange: ((Option?) -> Void)? = nil

    @FocusState private var focusedOption: Option?
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                    } label: {
                        SegmentLabel(
                            text: title(option),
                            isSelected: option == selection
                        )
                    }
                    .buttonStyle(SegmentButtonStyle(isSelected: option == selection))
                    .focused($focusedOption, equals: option)
                    .accessibilityValue(option == selection ? Text("Selected") : Text(verbatim: ""))
                }
            }
            .padding(SettingsRowMetrics.segmentedTrackInset)
            .background(
                Capsule(style: .continuous)
                    .fill(palette.cardSurface.opacity(0.45))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(palette.cardBorder.opacity(0.8), lineWidth: 1)
            )
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection)
        }
        .scrollClipDisabled()
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: focusedOption) { _, newValue in
            onFocusedOptionChange?(newValue)
        }
    }

    private struct SegmentLabel: View {
        let text: LocalizedStringResource
        let isSelected: Bool

        var body: some View {
            HStack(spacing: 8) {
                Text(text)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if isSelected {
                    SettingsCheckmark(isChecked: true)
                        .transition(.opacity)
                }
            }
        }
    }

    private struct SegmentButtonStyle: ButtonStyle {
        let isSelected: Bool

        func makeBody(configuration: Configuration) -> some View {
            SegmentBody(configuration: configuration, isSelected: isSelected)
        }

        private struct SegmentBody: View {
            let configuration: ButtonStyle.Configuration
            let isSelected: Bool
            @Environment(\.isFocused) private var isFocused
            @Environment(\.colorScheme) private var colorScheme
            @Environment(\.themePalette) private var palette

            private var focusThumbFill: Color { colorScheme == .dark ? .white : .black }
            private var focusThumbText: Color { colorScheme == .dark ? .black : .white }

            private var foreground: Color {
                if isFocused { return focusThumbText }
                if isSelected { return palette.primaryText }
                return palette.secondaryText
            }

            private var segmentFill: Color {
                if isFocused { return focusThumbFill }
                if isSelected { return palette.primaryText.opacity(0.14) }
                return .clear
            }

            var body: some View {
                configuration.label
                    .font(SettingsRowMetrics.titleFont)
                    .foregroundStyle(foreground)
                    .frame(minHeight: SettingsRowMetrics.minHeight(.primary))
                    .padding(.horizontal, SettingsRowMetrics.spacing(.secondary))
                    .padding(
                        .vertical,
                        SettingsRowMetrics.verticalPadding(.primary) - SettingsRowMetrics.segmentedTrackInset
                    )
                    .background {
                        Capsule(style: .continuous)
                            .fill(segmentFill)
                            .shadow(
                                color: .black.opacity(isFocused ? 0.25 : 0),
                                radius: isFocused ? 8 : 0,
                                y: isFocused ? 3 : 0
                            )
                    }
                    .scaleEffect(configuration.isPressed ? 0.97 : 1)
                    .animation(.easeOut(duration: 0.16), value: isFocused)
                    .animation(.easeOut(duration: 0.16), value: isSelected)
                    .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            }
        }
    }
}
#endif
