#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct OnboardingBrandMark: View {
    let brand: PlozzLogoChoice
    let modernAssets: Bundle
    @Environment(\.themePalette) private var palette

    public init(brand: PlozzLogoChoice, modernAssets: Bundle) {
        self.brand = brand
        self.modernAssets = modernAssets
    }

    public var body: some View {
        let variant = palette.isLight ? "Cobalt" : "Pastel"
        Group {
            if brand == .classic {
                Image("PlozzLogo").renderingMode(.original).resizable().interpolation(.none).scaledToFit()
            } else {
                let name = brand == .standard ? "BrandWordmark" : "BrandTvNeutral"
                Image(name + variant, bundle: modernAssets).renderingMode(.original).resizable().scaledToFit()
            }
        }
        .accessibilityLabel(Text(verbatim: "Plozz"))
    }
}
#endif
