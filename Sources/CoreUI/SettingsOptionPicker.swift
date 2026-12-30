#if canImport(SwiftUI)
import SwiftUI

public struct SettingsOptionPicker<Option: Hashable>: View {
    private let options: [Option]
    @Binding private var selection: Option
    private let title: (Option) -> LocalizedStringResource
    private let icon: (Option) -> String?
    private let onFocusChange: ((Bool) -> Void)?

    @FocusState private var focusedOption: Option?

    private var titleFont: Font {
        #if os(tvOS)
        SettingsRowMetrics.titleFont
        #else
        .headline
        #endif
    }

    public init(
        options: [Option],
        selection: Binding<Option>,
        icon: @escaping (Option) -> String? = { _ in nil },
        onFocusChange: ((Bool) -> Void)? = nil,
        title: @escaping (Option) -> LocalizedStringResource
    ) {
        self.options = options
        self._selection = selection
        self.icon = icon
        self.onFocusChange = onFocusChange
        self.title = title
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                ForEach(options, id: \.self) { option in
                    Button {
                        selection = option
                    } label: {
                        HStack(spacing: 10) {
                            if let symbol = icon(option) {
                                Image(systemName: symbol)
                            }
                            Text(title(option))
                            if selection == option {
                                Image(systemName: "checkmark.circle.fill")
                            }
                        }
                        .font(titleFont)
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(PlozzSeasonTabStyle(isSelected: selection == option))
                    .focused($focusedOption, equals: option)
                    .accessibilityValue(selection == option ? Text("Selected") : Text(verbatim: ""))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
        }
        .scrollClipDisabled()
        .onChange(of: focusedOption) { _, focused in
            onFocusChange?(focused != nil)
        }
    }
}

#endif
