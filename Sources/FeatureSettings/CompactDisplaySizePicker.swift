#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct CompactDisplaySizePicker: View {
    @Binding var selection: UIDensity
    @Environment(\.themePalette) private var palette

    private let swatchHeight: CGFloat = 150
    private let columnsPerRow = 3

    private var rows: [[UIDensity]] {
        stride(from: 0, to: UIDensity.allCases.count, by: columnsPerRow).map { start in
            Array(UIDensity.allCases[start..<min(start + columnsPerRow, UIDensity.allCases.count)])
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, rowDensities in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(rowDensities) { density in
                        PreviewCard(
                            title: density.displayName,
                            detail: density.detail,
                            isSelected: selection == density,
                            accent: palette.accent,
                            compact: true,
                            swatchHeight: swatchHeight,
                            action: { selection = density }
                        ) {
                            DisplaySizeSwatch(
                                density: density,
                                cornerRadius: PlozzTheme.Metrics.Radius.content
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
#endif
