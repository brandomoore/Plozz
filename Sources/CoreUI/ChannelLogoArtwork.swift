#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import SwiftUI
import UIKit

public enum ChannelLogoStyle: Equatable, Sendable {
    case plate
    case bare(qualityBadge: String? = nil)
    case panelLeading(qualityBadge: String? = nil)
}

public struct ChannelLogoArtwork: View {
    private let name: String
    private let logoURL: URL?
    private let size: CGSize
    private let cornerRadius: CGFloat
    private let artworkInset: CGFloat
    private let horizontalArtworkInset: CGFloat?
    private let usesControlBackground: Bool
    private let plozzChannelID: String?
    private let plozzChannelMood: LibraryChannelArtworkMood?
    private let style: ChannelLogoStyle
    private let logoNeedsDarkBackground: Bool
    private let placeholderScreeningKey: String?
    private let regionLabel: String?
    private let preparedArtworkCache: ThemedChannelLogoArtworkCache?
    @State private var loaded: LoadedLogo?
    @State private var screenedOut: URL?
    @Environment(\.themePalette) private var palette

    public init(
        name: String,
        logoURL: URL?,
        size: CGSize,
        cornerRadius: CGFloat,
        artworkInset: CGFloat? = nil,
        horizontalArtworkInset: CGFloat? = nil,
        plozzChannelID: String? = nil,
        plozzChannelMood: LibraryChannelArtworkMood? = nil,
        usesControlBackground: Bool = false,
        style: ChannelLogoStyle = .plate,
        logoNeedsDarkBackground: Bool = false,
        placeholderScreeningKey: String? = nil,
        regionLabel: String? = nil,
        preparedArtworkCache: ThemedChannelLogoArtworkCache? = nil
    ) {
        self.preparedArtworkCache = preparedArtworkCache
        self.placeholderScreeningKey = placeholderScreeningKey
        self.regionLabel = regionLabel
        self.name = name
        self.logoURL = logoURL
        self.size = size
        self.cornerRadius = cornerRadius
        self.artworkInset = artworkInset ?? size.height * 20 / 128
        self.horizontalArtworkInset = horizontalArtworkInset
        self.usesControlBackground = usesControlBackground
        self.plozzChannelID = plozzChannelID
        self.plozzChannelMood = plozzChannelMood
        self.style = style
        self.logoNeedsDarkBackground = logoNeedsDarkBackground
    }

    private var isScreenedOut: Bool {
        guard placeholderScreeningKey != nil, let logoURL else { return false }
        return screenedOut == logoURL || ChannelLogoPlaceholderGate.isKnownPlaceholder(logoURL)
    }

    private var current: LoadedLogo? {
        if isScreenedOut { return nil }
        if let loaded, loaded.url == logoURL { return loaded }
        guard let logoURL,
              let cached = HeroLogoMemo.value(for: HeroLogoMemo.key(for: [.remote(logoURL)])) else {
            return nil
        }
        return LoadedLogo(url: logoURL, processed: cached)
    }

    private var bareStyle: (badge: String?, leading: Bool)? {
        switch style {
        case let .bare(badge): (badge, false)
        case let .panelLeading(badge): (badge, true)
        case .plate: nil
        }
    }

    public var body: some View {
        if let logoURL, plozzChannelID == nil, bareStyle != nil || preparedArtworkCache != nil {
            BareChannelLogo(
                name: name, logoURL: logoURL, size: size, cornerRadius: cornerRadius,
                artworkInset: artworkInset, qualityBadge: bareStyle?.badge,
                providerRequestsDarkBackground: logoNeedsDarkBackground,
                placeholderScreeningKey: placeholderScreeningKey,
                isPanelLeading: bareStyle?.leading ?? false,
                regionLabel: regionLabel,
                preparedArtworkCache: preparedArtworkCache
            )
        } else {
            plateBody
        }
    }

    private var plateBody: some View {
        Group {
            if plozzChannelID != nil, logoURL == nil {
                PlozzChannelWordmark(
                    name: name, mood: plozzChannelMood ?? .neutral,
                    size: size, cornerRadius: cornerRadius, usesControlBackground: usesControlBackground
                )
            } else {
                ChannelLogoPlateContent(
                    name: name, image: current?.image,
                    plate: ChannelLogoPlate(tone: current?.tone, prefersLight: palette.isLight),
                    size: size, cornerRadius: cornerRadius, artworkInset: artworkInset,
                    rendersInkLight: ChannelLogoPlate.rendersInkLight(current?.tone, prefersLight: palette.isLight),
                    isTile: ChannelLogoPlate.showsAsTile(current?.tone),
                    hasSourcePlate: current?.tone?.backgroundPlate != nil,
                    usesControlBackground: usesControlBackground,
                    horizontalArtworkInset: horizontalArtworkInset
                )
            }
        }
        .task(id: logoURL) {
            guard let logoURL else {
                loaded = nil
                return
            }
            if let key = placeholderScreeningKey, await ChannelLogoPlaceholderGate.shared.rejects(url: logoURL, brandKey: key) {
                screenedOut = logoURL
                loaded = nil
                return
            }
            let prepared = await HeroLogoPipeline.shared.preparedLogo(for: .remote(logoURL))
            guard !Task.isCancelled else { return }
            loaded = prepared.map {
                let processed = HeroLogoAnalysis.analyze($0, backgroundSample: nil)
                HeroLogoMemo.store(processed, for: HeroLogoMemo.key(for: [.remote(logoURL)]))
                return LoadedLogo(url: logoURL, processed: processed)
            }
        }
        .accessibilityHidden(true)
    }

    private struct LoadedLogo {
        let url: URL
        let image: UIImage
        let tone: ResolvedLogoTone?

        init(url: URL, processed: ProcessedLogo) {
            self.url = url
            image = processed.image
            tone = processed.tone
        }
    }
}

struct BareChannelLogo: View {
    let name: String
    let logoURL: URL
    let size: CGSize
    let cornerRadius: CGFloat
    let artworkInset: CGFloat
    let qualityBadge: String?
    let providerRequestsDarkBackground: Bool
    var placeholderScreeningKey: String? = nil
    var isPanelLeading = false
    var regionLabel: String? = nil
    var preparedArtworkCache: ThemedChannelLogoArtworkCache? = nil
    @State private var loaded: Loaded?
    @State private var failedURL: URL?
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private struct LoadID: Hashable {
        let url: URL
        let theme: ChannelLogoExtraction.Theme
    }

    private struct Loaded {
        let url: URL
        let theme: ChannelLogoExtraction.Theme
        let prepared: ChannelLogoExtraction.Prepared
    }

    private var theme: ChannelLogoExtraction.Theme { palette.isLight ? .light : .dark }

    private var isScreenedOut: Bool {
        placeholderScreeningKey != nil && (failedURL == logoURL || ChannelLogoPlaceholderGate.isKnownPlaceholder(logoURL))
    }

    private var current: ChannelLogoExtraction.Prepared? {
        if isScreenedOut { return nil }
        if let preparedArtworkCache {
            return preparedArtworkCache.prepared(
                for: ThemedChannelLogoIdentity(url: logoURL, providerRequestsDarkBackground: providerRequestsDarkBackground),
                theme: theme)
        }
        if let loaded, loaded.url == logoURL, loaded.theme == theme { return loaded.prepared }
        return ChannelLogoExtractionLoader.cached(
            url: logoURL, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme
        )
    }

    var body: some View {
        if preparedArtworkCache != nil {
            content.accessibilityHidden(true)
        } else {
            content
                .task(id: LoadID(url: logoURL, theme: theme)) { await load() }
                .accessibilityHidden(true)
        }
    }

    private var content: some View {
        Group {
            if let prepared = current, prepared.needsTextFallback, !name.isEmpty {
                nameMark
            } else if let prepared = current, isPanelLeading {
                let aspect = Self.drawnAspect(of: prepared.image, fallback: prepared.aspect)
                let fitted = ChannelLogoExtraction.fittedSize(aspect: aspect, in: size, areaFill: ChannelLogoExtraction.panelAreaFill)
                ZStack(alignment: .topLeading) {
                    logo(prepared, size: fitted)
                    if let qualityBadge {
                        let badgeFont: CGFloat = 27
                        QualityBadge(text: qualityBadge, fontSize: badgeFont)
                            .offset(x: fitted.width, y: -badgeFont * 1.34 * ChannelLogoExtraction.GuideGeometry.badgeRise)
                    }
                }
                .frame(width: fitted.width, height: fitted.height, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let prepared = current, let regionLabel, qualityBadge == nil {
                labelledLogo(prepared, label: regionLabel)
            } else if let prepared = current {
                let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: size)
                let layout = geometry.layout(
                    aspect: Self.drawnAspect(of: prepared.image, fallback: prepared.aspect), badge: qualityBadge, inkFill: prepared.inkFill)
                ZStack(alignment: .topLeading) {
                    logo(prepared, size: layout.logo.size)
                        .offset(x: layout.logo.minX, y: layout.logo.minY)
                    if let qualityBadge, let badge = layout.badge {
                        QualityBadge(text: qualityBadge, fontSize: geometry.badgeFontSize)
                            .offset(x: badge.minX, y: badge.minY)
                    }
                }
                .frame(width: geometry.box.width, height: geometry.box.height, alignment: .topLeading)
                .frame(width: size.width, height: size.height)
            } else if failedURL == logoURL || isScreenedOut {
                ChannelLogoPlateContent(
                    name: name, image: nil,
                    plate: ChannelLogoPlate(tone: nil, prefersLight: palette.isLight),
                    size: size, cornerRadius: cornerRadius, artworkInset: artworkInset
                )
            } else if !name.isEmpty {
                nameMark
            } else {
                Color.clear.frame(width: size.width, height: size.height)
            }
        }
    }

    @ViewBuilder
    private var nameMark: some View {
        if isPanelLeading {
            nameText(in: size, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let box = ChannelLogoExtraction.GuideGeometry(cellSize: size).box
            nameText(in: box, alignment: .leading).frame(width: size.width, height: size.height)
        }
    }

    private func load() async {
        if let key = placeholderScreeningKey,
           await ChannelLogoPlaceholderGate.shared.rejects(url: logoURL, brandKey: key) {
            loaded = nil
            failedURL = logoURL
            return
        }
        let prepared = await ChannelLogoExtractionLoader.shared.prepared(
            url: logoURL, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme
        )
        guard !Task.isCancelled else { return }
        if let prepared {
            loaded = Loaded(url: logoURL, theme: theme, prepared: prepared)
            failedURL = nil
        } else {
            failedURL = logoURL
        }
    }

    private func labelledLogo(
        _ prepared: ChannelLogoExtraction.Prepared,
        label: String // l10n:content — station region, measured and drawn verbatim.
    ) -> some View {
        let box = ChannelLogoExtraction.GuideGeometry(cellSize: size).box
        let layout = ChannelLogoExtraction.labelledLayout(
            aspect: Self.drawnAspect(of: prepared.image, fallback: prepared.aspect), inkFill: prepared.inkFill, box: box, cell: size
        ) { ChannelLogoExtraction.labelInk(label, font: $0) }
        let font = UIFont.systemFont(ofSize: layout.fontSize, weight: .medium)
        let colour = ChannelLogoExtraction.RegionLabelStyle.colour(for: theme)
        return ZStack(alignment: .topLeading) {
            logo(prepared, size: layout.logo.size)
                .offset(x: layout.logo.minX, y: layout.logo.minY)
            Text(verbatim: label)
                .font(Font(font))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color(red: colour.rgb.0 / 255, green: colour.rgb.1 / 255, blue: colour.rgb.2 / 255).opacity(colour.opacity))
                .frame(width: size.width, height: font.lineHeight, alignment: .center)
                .offset(x: layout.inkShiftX, y: layout.baseline - font.ascender)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    static func drawnAspect(of image: UIImage, fallback: Double) -> Double {
        guard image.size.width > 0, image.size.height > 0 else { return fallback }
        return Double(image.size.width / image.size.height)
    }

    @ViewBuilder
    private func logo(_ prepared: ChannelLogoExtraction.Prepared, size: CGSize) -> some View {
        if prepared.isDark {
            Image(uiImage: prepared.image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
                .foregroundStyle(.white.opacity(0.9))
        } else {
            Image(uiImage: prepared.image)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: size.width, height: size.height)
        }
    }

    private func nameText(in box: CGSize, alignment: Alignment) -> some View {
        let fontSize = box.height * 0.36
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let layout = ChannelLogoExtraction.nameLayout(name, maxWidth: box.width) {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }
        return VStack(spacing: 0) {
            ForEach(Array(layout.lines.enumerated()), id: \.offset) { index, line in
                Text(line)
                    .font(PlozzTypography.font(size: fontSize * layout.scale, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsTightening(index == layout.lines.count - 1 ? false : true)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(palette.isLight ? Color(white: 0.1) : Color.white)
        .frame(width: box.width, height: box.height, alignment: .center)
    }
}

public struct QualityBadge: View {
    let text: String
    let fontSize: CGFloat

    public init(text: String, fontSize: CGFloat) {
        self.text = text
        self.fontSize = fontSize
    }

    public var body: some View {
        MediaBadgeChip(badge: .channelTag(text), adjacentSpacing: 0)
            .environment(\.mediaBadgeScale, fontSize / 15)
            .environment(\.metadataTextScale, 1)
            .fixedSize()
            .allowsHitTesting(false)
    }
}

struct ChannelLogoPlate: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(tone: ResolvedLogoTone?, prefersLight: Bool = false) {
        if let original = tone?.backgroundPlate,
           prefersLight || original.luminance < Self.lightPlateLuminance {
            red = original.red
            green = original.green
            blue = original.blue
            return
        }

        let usesLightBacking = Self.usesLightBacking(tone, prefersLight: prefersLight)
        let base = usesLightBacking
            ? (red: 1.0, green: 1.0, blue: 1.0)
            : (red: 0.14, green: 0.15, blue: 0.17)
        let ink = (red: tone?.red ?? 0, green: tone?.green ?? 0, blue: tone?.blue ?? 0)
        let chroma = max(ink.red, ink.green, ink.blue) - min(ink.red, ink.green, ink.blue)
        let tint = chroma > 0.12 ? (usesLightBacking ? 0.08 : 0.12) : 0
        let mean = (ink.red + ink.green + ink.blue) / 3
        let muted = (
            red: mean + (ink.red - mean) * 0.45,
            green: mean + (ink.green - mean) * 0.45,
            blue: mean + (ink.blue - mean) * 0.45
        )
        red = max(usesLightBacking ? 0 : base.red, base.red + (muted.red - base.red) * tint)
        green = max(usesLightBacking ? 0 : base.green, base.green + (muted.green - base.green) * tint)
        blue = max(usesLightBacking ? 0 : base.blue, base.blue + (muted.blue - base.blue) * tint)
    }

    static func usesLightBacking(_ tone: ResolvedLogoTone?, prefersLight: Bool) -> Bool {
        guard prefersLight else { return false }
        guard let tone else { return true }
        let paleInk = tone.luminance > 0.70 || tone.brightInk > 0.25
        return !paleInk
    }

    static func rendersInkLight(_ tone: ResolvedLogoTone?, prefersLight: Bool) -> Bool {
        guard !prefersLight, let tone else { return false }
        if let original = tone.backgroundPlate, original.luminance < lightPlateLuminance { return false }
        let chroma = max(tone.red, tone.green, tone.blue) - min(tone.red, tone.green, tone.blue)
        return tone.coverage < 0.85 && tone.brightInk < 0.04
            && tone.luminance < 0.18 && chroma < 0.08
    }

    private static let lightPlateLuminance = 0.55

    static func showsAsTile(_ tone: ResolvedLogoTone?) -> Bool {
        (tone?.coverage ?? 0) >= 0.85
    }

    var color: Color { Color(red: red, green: green, blue: blue) }
    var isLight: Bool { 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.55 }
}

struct ChannelLogoPlateContent: View {
    let name: String
    let image: UIImage?
    let plate: ChannelLogoPlate
    let size: CGSize
    let cornerRadius: CGFloat
    let artworkInset: CGFloat
    var rendersInkLight = false
    var isTile = false
    var hasSourcePlate = false
    var usesControlBackground = false
    var horizontalArtworkInset: CGFloat?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.channelLogoPreservesSourceCorners) private var preservesSourceCorners

    private var inset: CGFloat {
        if horizontalArtworkInset != nil, hasSourcePlate, let image,
           image.size.width <= image.size.height * 1.1 {
            return max(artworkInset, size.height / 6)
        }
        return isTile ? min(artworkInset, max(4, size.height * 8 / 128)) : artworkInset
    }

    private var fittedWidth: CGFloat {
        let width = max(1, size.width - (horizontalArtworkInset ?? inset) * 2)
        guard horizontalArtworkInset != nil, let image, image.size.height > 0 else { return width }
        let aspect = image.size.width / image.size.height
        return min(width, max(1, size.height - inset * 2) * max(1, aspect).squareRoot())
    }

    private var tileCornerRadius: CGFloat {
        preservesSourceCorners ? 0 : max(4, (size.height - inset * 2) * 0.08)
    }

    var body: some View {
        ZStack {
            if let image {
                if rendersInkLight {
                    Image(uiImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.white.opacity(0.92))
                } else if isTile {
                    Image(uiImage: image)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous))
                } else {
                    Image(uiImage: image)
                        .renderingMode(.original)
                        .resizable()
                        .scaledToFit()
                }
            } else {
                Text(name)
                    .font(PlozzTypography.font(size: size.height * 0.22, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(plate.isLight ? Color.black : Color.white)
            }
        }
        .frame(
            width: fittedWidth,
            height: max(1, size.height - inset * 2)
        )
        .frame(width: size.width, height: size.height)
        .background {
            plate.color.modifier(ChannelLogoNativeBackdrop(enabled: usesControlBackground))
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if !usesControlBackground {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        (plate.isLight ? Color.black : Color.white)
                            .opacity(contrast == .increased ? 0.4 : 0.14),
                        lineWidth: contrast == .increased ? 2 : 1
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct ChannelLogoPreservesSourceCornersKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    var channelLogoPreservesSourceCorners: Bool {
        get { self[ChannelLogoPreservesSourceCornersKey.self] }
        set { self[ChannelLogoPreservesSourceCornersKey.self] = newValue }
    }
}

public struct ChannelLogoPlateColors: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: 1)
    }

    public var isLight: Bool {
        0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.55
    }

    fileprivate init(_ plate: ChannelLogoPlate) {
        self.red = plate.red
        self.green = plate.green
        self.blue = plate.blue
    }
}

public struct ChannelLogoResolvedArtwork: @unchecked Sendable {
    public let image: UIImage
    public let plate: ChannelLogoPlateColors
    public let rendersInkLight: Bool
    public let isTile: Bool
    public let hasSourcePlate: Bool
}

@MainActor
public enum ChannelLogoUIKitLoader {
    public static func defaultPlate(prefersLight: Bool) -> ChannelLogoPlateColors {
        ChannelLogoPlateColors(ChannelLogoPlate(tone: nil, prefersLight: prefersLight))
    }

    public static func cached(for url: URL, prefersLight: Bool) -> ChannelLogoResolvedArtwork? {
        guard let processed = HeroLogoMemo.value(for: HeroLogoMemo.key(for: [.remote(url)])) else {
            return nil
        }
        return resolved(from: processed, prefersLight: prefersLight)
    }

    public static func load(for url: URL, prefersLight: Bool) async -> ChannelLogoResolvedArtwork? {
        if let hit = cached(for: url, prefersLight: prefersLight) { return hit }
        guard let prepared = await HeroLogoPipeline.shared.preparedLogo(for: .remote(url)) else {
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let processed = HeroLogoAnalysis.analyze(prepared, backgroundSample: nil)
        HeroLogoMemo.store(processed, for: HeroLogoMemo.key(for: [.remote(url)]))
        return resolved(from: processed, prefersLight: prefersLight)
    }

    private static func resolved(from processed: ProcessedLogo, prefersLight: Bool) -> ChannelLogoResolvedArtwork {
        ChannelLogoResolvedArtwork(
            image: processed.image,
            plate: ChannelLogoPlateColors(ChannelLogoPlate(tone: processed.tone, prefersLight: prefersLight)),
            rendersInkLight: ChannelLogoPlate.rendersInkLight(processed.tone, prefersLight: prefersLight),
            isTile: ChannelLogoPlate.showsAsTile(processed.tone),
            hasSourcePlate: processed.tone.backgroundPlate != nil
        )
    }
}
#endif
