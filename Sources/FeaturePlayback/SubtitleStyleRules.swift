#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreMedia
import CoreModels
import CoreUI
import UIKit

extension SubtitleStyle {
    @MainActor public func textStyleRules() -> [AVTextStyleRule]? {
        guard !followsSystemStyle else { return nil }

        var backgroundColor = background.isEnabled ? background.color : .clear
        backgroundColor.alpha *= opacity
        var foregroundColor = textColor
        foregroundColor.alpha *= opacity
        var lineBackgroundColor = glyphBackground
        lineBackgroundColor.alpha *= opacity

        var styles: [String: Any] = [:]
        styles[kCMTextMarkupAttribute_ForegroundColorARGB as String] = foregroundColor.argbArray
        styles[kCMTextMarkupAttribute_BackgroundColorARGB as String] = backgroundColor.argbArray
        styles[kCMTextMarkupAttribute_CharacterBackgroundColorARGB as String] = lineBackgroundColor.argbArray
        styles[kCMTextMarkupAttribute_BoldStyle as String] = fontWeight == .bold || fontWeight == .semibold
        switch systemFont {
        case .caption(let family):
            styles[kCMTextMarkupAttribute_GenericFontFamilyName as String] = family.cmFontName
        case .named(let name):
            styles[kCMTextMarkupAttribute_FontFamilyName as String] = UIFont(name: name, size: 30)?.familyName ?? name
        case nil:
            if let face = fontFamily.postScriptNameCandidates(weight: fontWeight).first {
                styles[kCMTextMarkupAttribute_FontFamilyName as String] = UIFont(name: face, size: 30)?.familyName ?? face
            }
            if fontDescriptor != nil, let descriptor = resolvedFontDescriptor {
                styles[kCMTextMarkupAttribute_FontFamilyName as String] = UIFont(descriptor: descriptor, size: 30).familyName
                styles[kCMTextMarkupAttribute_GenericFontFamilyName as String] = nil
                styles[kCMTextMarkupAttribute_BoldStyle as String] = descriptor.symbolicTraits.contains(.traitBold)
                styles[kCMTextMarkupAttribute_ItalicStyle as String] = descriptor.symbolicTraits.contains(.traitItalic)
            }
        }
        if !usesSourcePosition {
            styles[kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String] =
                min(max((1 - verticalPosition) * 100, 0), 100)
        }
        styles[kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String] =
            max(1.0, 5.0 * fontScale)
        // AVFoundation accepts only one character edge style, so an explicit outline takes
        // precedence over a shadow.
        styles[kCMTextMarkupAttribute_CharacterEdgeStyle as String] =
            border.isEnabled ? kCMTextMarkupCharacterEdgeStyle_Uniform as String : edge.style.cmEdgeStyle

        guard let rule = AVTextStyleRule(textMarkupAttributes: styles) else { return nil }
        return [rule]
    }
}

private extension SubtitleSystemFont.CaptionFamily {
    var cmFontName: String {
        switch self {
        case .default: kCMTextMarkupGenericFontName_Default as String
        case .monospacedSerif: kCMTextMarkupGenericFontName_MonospaceSerif as String
        case .proportionalSerif: kCMTextMarkupGenericFontName_ProportionalSerif as String
        case .monospacedSansSerif: kCMTextMarkupGenericFontName_MonospaceSansSerif as String
        case .proportionalSansSerif: kCMTextMarkupGenericFontName_ProportionalSansSerif as String
        case .casual: kCMTextMarkupGenericFontName_Casual as String
        case .cursive: kCMTextMarkupGenericFontName_Cursive as String
        case .smallCapitals: kCMTextMarkupGenericFontName_SmallCapital as String
        }
    }
}

private extension SubtitleEdgeStyle {
    var cmEdgeStyle: String {
        switch self {
        case .none: return kCMTextMarkupCharacterEdgeStyle_None as String
        case .dropShadow: return kCMTextMarkupCharacterEdgeStyle_DropShadow as String
        case .raised: return kCMTextMarkupCharacterEdgeStyle_Raised as String
        case .depressed: return kCMTextMarkupCharacterEdgeStyle_Depressed as String
        case .uniform: return kCMTextMarkupCharacterEdgeStyle_Uniform as String
        }
    }
}

#endif
