#if os(macOS)
import SwiftUI

// macOS Picker can enable disabled tags. Keep unavailable choices visible
// with native menu checkmarks, including a saved value outside the current list.
package struct MacMenuChoices<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let isEnabled: (Value) -> Bool
    let label: (Value) -> Text

    package init(_ options: [Value], selection: Binding<Value>, isEnabled: @escaping (Value) -> Bool = { _ in true },
                 label: @escaping (Value) -> Text) {
        self.options = options
        _selection = selection
        self.isEnabled = isEnabled
        self.label = label
    }

    package var body: some View {
        Group {
            ForEach(options, id: \.self) { option in
                Toggle(isOn: Binding(
                    get: { selection == option },
                    set: { if $0 && isEnabled(option) { selection = option } }
                )) {
                    label(option)
                }
                .disabled(!isEnabled(option))
            }
            if !options.contains(selection) {
                Toggle(isOn: .constant(true)) { label(selection) }.disabled(true)
            }
        }
        .toggleStyle(.automatic)
    }
}
#endif
