#if canImport(SwiftUI)
import SwiftUI
import CoreUI
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

enum HomeHeroLayout {
    static var screenHeight: CGFloat {
        #if canImport(UIKit)
        UIScreen.main.bounds.height
        #else
        1080
        #endif
    }

    static var screenWidth: CGFloat {
        #if canImport(UIKit)
        UIScreen.main.bounds.width
        #else
        1920
        #endif
    }

    static let contentBottomInset: CGFloat = 222

    static let contentColumnSpacing: CGFloat = 12

    static let rowOverlap: CGFloat = 132

    static var contentLeadingPadding: CGFloat { PlozzTheme.Metrics.heroLeadingPadding }
}

enum HeroLogoLayout {
    static let budget = HeroLogoSizing.Layout.television.budget

    static let box: CGSize = HeroLogoFit.pinnedBox(
        budget: budget,
        drawnWidth: budget.width
    )

    static func box(fitting availableWidth: CGFloat) -> CGSize {
        let column = min(availableWidth, budget.width)
        guard column < budget.width else { return box }
        return HeroLogoFit.pinnedBox(
            budget: CGSize(width: column, height: budget.height),
            drawnWidth: column
        )
    }

    static func box(size: HeroLogoSize, availableWidth: CGFloat = .infinity) -> CGSize {
        HeroLogoSizing.box(for: .television, size: size, availableWidth: availableWidth)
    }
}

#endif
