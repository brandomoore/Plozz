#if canImport(UIKit) && canImport(SwiftUI)
import CoreUI
import SwiftUI
import UIKit

public struct PlozzLogoPicker: View {
    @Environment(\.themePalette) private var palette
    @State private var failure: String?
    #if os(iOS)
    @State private var iconCardWidth: CGFloat = 0
    #endif
    private let selection = PlozzBrandSelection.shared

    public init() {}

    public var body: some View {
        Group {
            #if os(iOS)
            AppearancePreviewStrip {
                ForEach(PlozzBrand.allCases) { option($0) }
            }
            #else
            HStack(alignment: .top, spacing: 16) {
                ForEach(PlozzBrand.allCases) { option($0) }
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

    private func option(_ brand: PlozzBrand) -> some View {
        #if os(iOS)
        let inset = MobileSettingsMetrics.previewCardInset
        let radius = MobileSettingsMetrics.previewCardCornerRadius
        let iconSide: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 76 : 60
        let swatchHeight: CGFloat? = max(iconSide, iconCardWidth - 2 * inset)
        #else
        let inset = PlozzTheme.Metrics.Radius.inset
        let radius = PlozzTheme.Metrics.Radius.panel
        let swatchHeight: CGFloat? = nil
        #endif
        return PreviewCard(
            title: brand.title, isSelected: selection.current == brand,
            accent: palette.accent, compact: true, swatchHeight: swatchHeight, titleLineLimit: nil,
            titleSizeGroup: PlozzBrand.allCases.map(\.title), cornerRadius: radius, contentInset: inset,
            action: {
                Task {
                    do { try await selection.select(brand) }
                    catch { failure = error.localizedDescription }
                }
            }
        ) {
            let image = Image("BrandPreview\(brand.rawValue)").resizable().scaledToFit()
            #if os(iOS)
            image.frame(width: iconSide, height: iconSide)
            #else
            image.clipShape(RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.content))
            #endif
        }
        #if os(iOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { iconCardWidth = $0 }
        #endif
        .accessibilityLabel(Text(brand.title))
        .accessibilityAddTraits(selection.current == brand ? .isSelected : [])
        .accessibilityIdentifier("plozz-logo-\(brand.rawValue)")
    }
}
#endif
