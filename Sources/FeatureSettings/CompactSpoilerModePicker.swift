#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct SpoilerModePicker: View {
    @Binding var mode: SpoilerSettings.Mode
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(SpoilerSettings.Mode.allCases, id: \.self) { option in
                PreviewCard(
                    title: option.displayName,
                    isSelected: mode == option,
                    accent: palette.accent,
                    compact: true,
                    action: { mode = option }
                ) {
                    SpoilerModeSwatch(mode: option, cornerRadius: PlozzTheme.Metrics.Radius.content)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
