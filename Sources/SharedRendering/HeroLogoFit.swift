import CoreGraphics
import Foundation

public enum HeroLogoFit {

    package static let targetAreaFraction: CGFloat = 0.775

    package static let widthFlex: CGFloat = 1.25

    package static let heightFlex: CGFloat = 1.5

    // MARK: Ink

    package static let referenceInk: Double = 0.32

    package static let inkCorrectionStrength: Double = 0.35

    package static let minInkScale: CGFloat = 0.88
    package static let maxInkScale: CGFloat = 1.22

    package static let inkFadeStart: Double = 0.62
    package static let inkFadeEnd: Double = 0.9

    package static func inkScale(coverage: Double) -> CGFloat {
        guard coverage > 0 else { return 1 }
        let ratio = referenceInk / coverage
        let full = CGFloat(pow(ratio, inkCorrectionStrength))
        let clamped = min(maxInkScale, max(minInkScale, full))
        guard coverage > inkFadeStart else { return clamped }
        guard coverage < inkFadeEnd else { return 1 }
        let t = (coverage - inkFadeStart) / (inkFadeEnd - inkFadeStart)
        let smooth = t * t * (3 - 2 * t)
        return clamped + (1 - clamped) * CGFloat(smooth)
    }

    public static func fittedSize(
        for imageSize: CGSize,
        maxWidth: CGFloat,
        maxHeight: CGFloat,
        coverage: Double = 1,
        constrainsToBounds: Bool = false
    ) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, maxWidth > 0, maxHeight > 0 else {
            return CGSize(width: maxWidth, height: maxHeight)
        }
        let aspect = imageSize.height / imageSize.width
        let ink = inkScale(coverage: coverage)
        let target = maxWidth * maxHeight * targetAreaFraction * ink * ink
        let widthCeiling = maxWidth * (constrainsToBounds ? 1 : widthFlex)
        let heightCeiling = maxHeight * (constrainsToBounds ? 1 : heightFlex)

        var width = (target / aspect).squareRoot()
        var height = width * aspect

        if width > widthCeiling {
            width = widthCeiling
            height = width * aspect
        }
        if height > heightCeiling {
            height = heightCeiling
            width = height / aspect
        }
        return CGSize(width: width, height: height)
    }

    public static func pinnedBox(
        budget: CGSize,
        drawnWidth: CGFloat,
        maxHeight: CGFloat = .infinity
    ) -> CGSize {
        guard budget.width > 0, budget.height > 0, drawnWidth > 0 else { return budget }
        let width = max(1, min(budget.width, drawnWidth / widthFlex))
        let height = min(maxHeight, budget.width * budget.height / width)
        return CGSize(width: width, height: max(1, height))
    }
}
