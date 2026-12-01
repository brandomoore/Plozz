#if canImport(UIKit) && canImport(SwiftUI)
import CoreUI
import SwiftUI
import UIKit

public struct PlozzLogoPicker: View {
    @Environment(\.themePalette) private var palette
    @State private var failure: String?
    private let selection = PlozzBrandSelection.shared

    public init() {}

    public var body: some View {
        Group {
            #if os(iOS)
            AppearancePreviewLayout(options: PlozzBrand.allCases) { brand, row in
                option(brand, row: row)
            }
            #else
            HStack(alignment: .top, spacing: 16) {
                ForEach(PlozzBrand.allCases) { option($0, row: PlozzBrand.allCases) }
            }
            #endif
        }
        .disabled(selection.changing)
        .alert("Couldn't change the app icon", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(verbatim: failure ?? "") }
    }

    private func option(_ brand: PlozzBrand, row: [PlozzBrand]) -> some View {
        #if os(iOS)
        let inset = MobileSettingsMetrics.previewCardInset
        let radius = MobileSettingsMetrics.previewCardCornerRadius
        let swatchRadius = MobileSettingsMetrics.previewContentCornerRadius
        #else
        let inset = PlozzTheme.Metrics.Radius.inset
        let radius = PlozzTheme.Metrics.Radius.panel
        let swatchRadius = PlozzTheme.Metrics.Radius.content
        #endif
        return PreviewCard(
            title: brand.title, isSelected: selection.current == brand,
            accent: palette.accent, compact: true, titleLineLimit: nil,
            titleSizeGroup: row.map(\.title), cornerRadius: radius, contentInset: inset,
            action: {
                Task {
                    do { try await selection.select(brand) }
                    catch { failure = error.localizedDescription }
                }
            }
        ) {
            Image("BrandPreview\(brand.rawValue)").resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: swatchRadius))
        }
        .accessibilityLabel(Text(brand.title))
        .accessibilityAddTraits(selection.current == brand ? .isSelected : [])
        .accessibilityIdentifier("plozz-logo-\(brand.rawValue)")
    }
}
#endif
