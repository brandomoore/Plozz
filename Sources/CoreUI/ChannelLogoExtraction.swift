#if canImport(UIKit)
import CoreGraphics
import CoreModels
import CoreText
import Foundation
import ImageIO
import OSLog
import UIKit

struct ChannelLogoPixels: Equatable {
    let width: Int
    let height: Int
    let bytes: [UInt8]

    init?(width: Int, height: Int, bytes: [UInt8]) {
        guard width > 0, height > 0, bytes.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
    }
}

struct ChannelLogoPixelRect: Equatable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
}

enum ChannelLogoExtraction {
    static let trimAlphaThreshold = 12
    static let darkLuminanceThreshold = 0.28
    static let areaFill = 0.42
    static let panelAreaFill = 0.5

    static func trimRect(_ pixels: ChannelLogoPixels) -> ChannelLogoPixelRect? {
        var minX = pixels.width, minY = pixels.height, maxX = -1, maxY = -1
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<pixels.height {
                let row = y * pixels.width
                for x in 0..<pixels.width where Int(bytes[(row + x) * 4 + 3]) > trimAlphaThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    maxY = y
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return ChannelLogoPixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    static func inkFill(_ pixels: ChannelLogoPixels) -> Double {
        guard let trim = trimRect(pixels) else { return 1 }
        var ink = 0
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for y in trim.y..<(trim.y + trim.height) {
                for x in trim.x..<(trim.x + trim.width) where Int(bytes[(y * pixels.width + x) * 4 + 3]) > trimAlphaThreshold { ink += 1 }
            }
        }
        return Double(ink) / Double(trim.width * trim.height)
    }

    static let v2bTargetInkFill = 0.60
    static let v2bMaximumHeightShare = 0.85

    static func v2bSize(aspect: Double, inkFill: Double, in box: CGSize) -> CGSize {
        let base = fittedSize(aspect: aspect, in: box)
        guard base.width > 0, inkFill > 0, inkFill < v2bTargetInkFill else { return base }
        var scale = (v2bTargetInkFill / inkFill).squareRoot()
        scale = min(scale, Double(box.width) / Double(base.width), v2bMaximumHeightShare * Double(box.height) / Double(base.height))
        scale = max(1, scale)
        return CGSize(width: base.width * scale, height: base.height * scale)
    }

    static func colourProfile(_ pixels: ChannelLogoPixels) -> LogoColourProfile? {
        LogoColourProfile(straightRGBA: pixels.bytes)
    }

    static let darkInkMaxChannel = 102
    static let wholeSilhouetteInkShare = 0.85
    static let inkOnlyShare = 0.5
    static let seeThroughInkOnlyShare = 0.3
    static let seeThroughShare = 0.2

    enum Theme: String, Sendable { case dark, light }

    static func clashes(_ r: UInt8, _ g: UInt8, _ b: UInt8, on theme: Theme) -> Bool {
        switch theme {
        case .dark: Int(max(r, g, b)) <= darkInkMaxChannel
        case .light: Int(min(r, g, b)) >= lightInkMinChannel
        }
    }
    static let lightInkMinChannel = 190
    static let lightThemeInk: (UInt8, UInt8, UInt8) = (24, 24, 26)

    enum InkTreatment: Equatable {
        case unchanged
        case whole
        case inkOnly
    }

    static func inkTreatment(_ pixels: ChannelLogoPixels, theme: Theme = .dark) -> InkTreatment {
        treatment(for: inkShare(pixels, theme: theme))
    }

    static func treatment(for measured: (share: Double, seeThrough: Bool)?) -> InkTreatment {
        guard let measured else { return .unchanged }
        if measured.share >= wholeSilhouetteInkShare { return .whole }
        return measured.share >= (measured.seeThrough ? seeThroughInkOnlyShare : inkOnlyShare) ? .inkOnly : .unchanged
    }

    static func inkShare(_ pixels: ChannelLogoPixels, theme: Theme = .dark) -> (share: Double, seeThrough: Bool)? {
        var dark = 0, total = 0, empty = 0
        pixels.bytes.withUnsafeBufferPointer { bytes in
            var index = 0
            while index < bytes.count {
                let alpha = Int(bytes[index + 3])
                if alpha <= trimAlphaThreshold { empty += 1 }
                if alpha > trimAlphaThreshold {
                    total += alpha
                    if clashes(bytes[index], bytes[index + 1], bytes[index + 2], on: theme) { dark += alpha }
                }
                index += 4
            }
        }
        guard total > 0 else { return nil }
        return (Double(dark) / Double(total), Double(empty) / Double(pixels.width * pixels.height) >= seeThroughShare)
    }

    static func whiteningDarkInk(_ pixels: ChannelLogoPixels, theme: Theme = .dark, protecting kept: [Bool]? = nil) -> ChannelLogoPixels {
        var bytes = pixels.bytes
        var index = 0
        let ink: (UInt8, UInt8, UInt8) = theme == .dark ? (255, 255, 255) : lightThemeInk
        while index < bytes.count {
            if clashes(bytes[index], bytes[index + 1], bytes[index + 2], on: theme), !(kept?[index / 4] ?? false) {
                bytes[index] = ink.0
                bytes[index + 1] = ink.1
                bytes[index + 2] = ink.2
            }
            index += 4
        }
        return ChannelLogoPixels(width: pixels.width, height: pixels.height, bytes: bytes) ?? pixels
    }

    static func isDark(_ pixels: ChannelLogoPixels, providerRequestsDarkBackground: Bool, theme: Theme = .dark) -> Bool {
        theme == .dark && (providerRequestsDarkBackground || inkTreatment(pixels) == .whole)
    }

    static func fittedSize(aspect: Double, in box: CGSize, areaFill: Double = areaFill) -> CGSize {
        guard aspect > 0, aspect.isFinite, box.width > 0, box.height > 0 else { return .zero }
        let height = (areaFill * Double(box.width) * Double(box.height) / aspect).squareRoot()
        let width = height * aspect
        let scale = min(1, Double(box.width) / width, Double(box.height) / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    struct GuideGeometry: Equatable {
        static let referenceCellSize = CGSize(width: 252, height: 82)
        static let referenceBoxSize = CGSize(width: 164, height: 52)
        static let referenceBadgeFontSize: CGFloat = 15
        static let badgeWidthPerFontSize: CGFloat = 2.5

        let box: CGSize
        let badgeFontSize: CGFloat

        init(cellSize: CGSize) {
            let widthScale = cellSize.width / Self.referenceCellSize.width
            let heightScale = cellSize.height / Self.referenceCellSize.height
            box = CGSize(
                width: max(1, Self.referenceBoxSize.width * widthScale),
                height: max(1, Self.referenceBoxSize.height * heightScale)
            )
            badgeFontSize = Self.referenceBadgeFontSize * min(widthScale, heightScale)
        }

        var badgeWidth: CGFloat { (badgeFontSize * Self.badgeWidthPerFontSize).rounded() }

        var badgeHeight: CGFloat { GuideChannelLogoView.badgeSize("4K", fontSize: badgeFontSize).height }

        static let badgeRise: CGFloat = 0.22

        func badgeWidth(of text: String) -> CGFloat {
            GuideChannelLogoView.badgeSize(text, fontSize: badgeFontSize).width
        }

        func logoSize(aspect: Double, hasBadge: Bool, inkFill: Double = 1) -> CGSize {
            logoSize(aspect: aspect, inkFill: inkFill, reservingBadgeWidth: hasBadge ? badgeWidth : 0)
        }

        func layout(aspect: Double, badge: String?, inkFill: Double = 1) -> (logo: CGRect, badge: CGRect?) {
            let size = logoSize(aspect: aspect, inkFill: inkFill, reservingBadgeWidth: badge == nil ? 0 : badgeWidth)
            let logo = CGRect(
                x: (box.width - size.width) / 2, y: (box.height - size.height) / 2,
                width: size.width, height: size.height)
            guard let badge else { return (logo, nil) }
            return (logo, CGRect(
                x: logo.maxX, y: logo.minY - badgeHeight * Self.badgeRise,
                width: badgeWidth(of: badge), height: badgeHeight))
        }

        private func logoSize(aspect: Double, inkFill: Double, reservingBadgeWidth reserved: CGFloat) -> CGSize {
            let size = ChannelLogoExtraction.v2bSize(aspect: aspect, inkFill: inkFill, in: box)
            guard reserved > 0, size.width > 0 else { return size }
            let room = max(1, box.width - reserved)
            let scale = min(1, room / size.width)
            return CGSize(width: size.width * scale, height: size.height * scale)
        }
    }

    struct Prepared: @unchecked Sendable {
        let image: UIImage
        let aspect: Double
        let isDark: Bool
        let isLowQuality: Bool
        var readableShare: Double = 1
        var needsTextFallback = false
        var inkFill: Double = 1
    }

    static let minimumIconLongSide = 160
    static let minimumSeeThroughShare = 0.12
    static let acceptableIconAspect: ClosedRange<Double> = 0.25...8

    static let darkRowRGB: (Double, Double, Double) = (25, 25, 27)
    static let lightRowRGB: (Double, Double, Double) = (240, 240, 240)

    static let minimumReadableInkShare = 0.75
    static let minimumInkContrast = 3.0
    static let coreInkMinAlpha = 128

    static let minimumOriginalSeeThroughShare = 0.12

    static func seeThroughShare(_ pixels: ChannelLogoPixels) -> Double {
        var clear = 0, index = 3
        while index < pixels.bytes.count {
            if Int(pixels.bytes[index]) < opaqueAlphaThreshold { clear += 1 }
            index += 4
        }
        return Double(clear) / Double(max(pixels.bytes.count / 4, 1))
    }

    static func isQualityIcon(_ pixels: ChannelLogoPixels) -> Bool {
        guard let trim = trimRect(pixels), max(trim.width, trim.height) >= minimumIconLongSide else { return false }
        guard acceptableIconAspect.contains(Double(trim.width) / Double(trim.height)) else { return false }
        var seeThrough = 0, total = 0
        for y in trim.y..<(trim.y + trim.height) {
            var index = (y * pixels.width + trim.x) * 4 + 3
            for _ in 0..<trim.width {
                if Int(pixels.bytes[index]) < opaqueAlphaThreshold { seeThrough += 1 }
                total += 1
                index += 4
            }
        }
        return Double(seeThrough) / Double(max(total, 1)) >= minimumSeeThroughShare
    }

    private static let linearLight: [Double] = (0...255).map { c in
        let v = Double(c) / 255
        return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func relativeLuminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func lin(_ c: Double) -> Double {
            let i = min(255, max(0, Int(c.rounded())))
            return linearLight[i]
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func readableInkShare(_ pixels: ChannelLogoPixels, row: (Double, Double, Double), inkOverride: (Double, Double, Double)? = nil, inkAlpha: Double = 1) -> Double {
        let rowL = relativeLuminance(row.0, row.1, row.2)
        var good = 0.0, total = 0.0, index = 0
        while index < pixels.bytes.count {
            let alpha = Int(pixels.bytes[index + 3])
            if alpha >= coreInkMinAlpha {
                let ink = inkOverride ?? (Double(pixels.bytes[index]), Double(pixels.bytes[index + 1]), Double(pixels.bytes[index + 2]))
                let a = inkAlpha
                let l = relativeLuminance(ink.0 * a + row.0 * (1 - a), ink.1 * a + row.1 * (1 - a), ink.2 * a + row.2 * (1 - a))
                let ratio = (max(l, rowL) + 0.05) / (min(l, rowL) + 0.05)
                let weight = Double(alpha) / 255
                total += weight
                if ratio >= minimumInkContrast { good += weight }
            }
            index += 4
        }
        return total == 0 ? 1 : good / total
    }

    static func readableShare(_ pixels: ChannelLogoPixels, silhouette: Bool, theme: Theme) -> Double {
        readableInkShare(
            pixels, row: theme == .dark ? darkRowRGB : lightRowRGB,
            inkOverride: silhouette ? (255, 255, 255) : nil, inkAlpha: silhouette ? 0.9 : 1)
    }

    static let lowQualityLongSide = 48

    static let opaqueAlphaThreshold = 250

    static func isOpaque(_ pixels: ChannelLogoPixels) -> Bool {
        var index = 3
        while index < pixels.bytes.count {
            if Int(pixels.bytes[index]) < opaqueAlphaThreshold { return false }
            index += 4
        }
        return true
    }

    static let boxedTransparentFraction = 0.05

    static func isMostlyOpaque(_ pixels: ChannelLogoPixels) -> Bool {
        let total = pixels.bytes.count / 4
        guard total > 0 else { return false }
        var transparent = 0
        var index = 3
        while index < pixels.bytes.count {
            if Int(pixels.bytes[index]) < opaqueAlphaThreshold { transparent += 1 }
            index += 4
        }
        return Double(transparent) / Double(total) <= boxedTransparentFraction
    }

    static func withoutBackgroundBox(_ data: Data) -> (CGImage, ChannelLogoPixels)? {
        strippingBackground(data).map { ($0.image, $0.pixels) }
    }

    static func strippingBackground(_ data: Data) -> (image: CGImage, pixels: ChannelLogoPixels, originalSeeThrough: Double)? {
        guard var cgImage = decode(data), var pixels = rgbaPixels(cgImage) else { return nil }
        let originalSeeThrough = seeThroughShare(pixels)
        if isMostlyOpaque(pixels),
           let stripped = UIImage(cgImage: cgImage).preparedAsHeroLogo()?.image.cgImage,
           let strippedPixels = rgbaPixels(stripped) {
            cgImage = stripped
            pixels = strippedPixels
        }
        if isMostlyOpaque(pixels),
           let cleared = removingEdgeBackground(pixels), let clearedImage = makeImage(cleared) {
            cgImage = clearedImage
            pixels = cleared
        }
        return (cgImage, pixels, originalSeeThrough)
    }

    struct RegionLabelStyle: Equatable {
        static let heightShare: CGFloat = 0.28
        static let inkGap: CGFloat = 4
        static let darkOpacity = 0.8
        static let lightOpacity = 0.72
        static func colour(for theme: Theme) -> (rgb: (Double, Double, Double), opacity: Double) {
            switch theme {
            case .dark: ((255, 255, 255), darkOpacity)
            case .light: ((Double(lightThemeInk.0), Double(lightThemeInk.1), Double(lightThemeInk.2)), lightOpacity)
            }
        }
        static func contrast(on theme: Theme) -> Double {
            let style = colour(for: theme)
            let row = theme == .dark ? darkRowRGB : lightRowRGB
            func blend(_ ink: Double, _ back: Double) -> Double { style.opacity * ink + (1 - style.opacity) * back }
            let text = relativeLuminance(blend(style.rgb.0, row.0), blend(style.rgb.1, row.1), blend(style.rgb.2, row.2))
            let back = relativeLuminance(row.0, row.1, row.2)
            return (max(text, back) + 0.05) / (min(text, back) + 0.05)
        }
    }

    struct LabelInk: Equatable {
        var bounds: CGRect
        var advance: CGFloat
    }

    static func labelInk(_ text: String, font: UIFont) -> LabelInk {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        return LabelInk(bounds: CTLineGetImageBounds(line, context), advance: advance)
    }

    struct LabelledLogoLayout: Equatable {
        var logo: CGRect
        var fontSize: CGFloat
        var baseline: CGFloat
        var inkShiftX: CGFloat
        var inkTop: CGFloat
        var inkBottom: CGFloat
    }

    static func labelledLayout(
        aspect: Double, inkFill: Double = 1, box: CGSize, cell: CGSize, labelInk measure: (UIFont) -> LabelInk
    ) -> LabelledLogoLayout {
        var fontSize = cell.height * RegionLabelStyle.heightShare
        var font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
        var ink = measure(font)
        for _ in 0..<4 where ink.bounds.width > box.width + 0.25 && ink.bounds.width > 0 {
            fontSize *= box.width / ink.bounds.width * 0.995
            font = UIFont.systemFont(ofSize: fontSize, weight: .medium)
            ink = measure(font)
        }
        var logo = v2bSize(aspect: aspect, inkFill: inkFill, in: box)
        let room = cell.height - RegionLabelStyle.inkGap - ink.bounds.height
        if logo.height > room, room > 0 {
            let scale = room / logo.height
            logo = CGSize(width: logo.width * scale, height: logo.height * scale)
        }
        let block = logo.height + RegionLabelStyle.inkGap + ink.bounds.height
        let top = (cell.height - block) / 2
        let inkTop = top + logo.height + RegionLabelStyle.inkGap
        let baseline = inkTop + ink.bounds.maxY
        return LabelledLogoLayout(
            logo: CGRect(x: (cell.width - logo.width) / 2, y: top, width: logo.width, height: logo.height),
            fontSize: fontSize, baseline: baseline,
            inkShiftX: ink.advance / 2 - (ink.bounds.minX + ink.bounds.width / 2),
            inkTop: inkTop, inkBottom: inkTop + ink.bounds.height)
    }

    struct NameLayout: Equatable {
        var lines: [String]
        var scale: Double
        var truncatesLastLine: Bool
    }
    static let minimumNameScale = 0.8

    static func nameLayout(_ name: String, maxWidth: Double, width measure: (String) -> Double) -> NameLayout {
        let words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return NameLayout(lines: [], scale: 1, truncatesLastLine: false) }
        let whole = words.joined(separator: " ")
        var lines = [whole]
        if measure(whole) > maxWidth, words.count > 1 {
            var best: (longer: Double, split: Int)?
            for split in 1..<words.count {
                let first = words[..<split].joined(separator: " "), second = words[split...].joined(separator: " ")
                let longer = max(measure(first), measure(second))
                if best == nil || longer < best!.longer - 0.0001 { best = (longer, split) }
            }
            if let best {
                lines = [words[..<best.split].joined(separator: " "), words[best.split...].joined(separator: " ")]
            }
        }
        let longest = lines.map(measure).max() ?? 0
        let scale = longest <= maxWidth ? 1 : max(minimumNameScale, maxWidth / longest)
        return NameLayout(lines: lines, scale: scale, truncatesLastLine: longest * scale > maxWidth + 0.0001)
    }

    static let filledShapeMinFill = 0.55
    static let filledShapeMinCounter = 0.03

    static func filledShapePixels(_ pixels: ChannelLogoPixels, theme: Theme) -> [Bool]? {
        let width = pixels.width, height = pixels.height
        let count = width * height
        var isInk = [Bool](repeating: false, count: count)
        var any = false
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for i in 0..<count where Int(bytes[i * 4 + 3]) >= coreInkMinAlpha && clashes(bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2], on: theme) {
                isInk[i] = true
                any = true
            }
        }
        guard any else { return nil }
        var visited = [Bool](repeating: false, count: count)
        var kept = [Bool](repeating: false, count: count)
        var keptAny = false
        var stack: [Int] = []
        for start in 0..<count where isInk[start] && !visited[start] {
            var members: [Int] = []
            var minX = width, maxX = 0, minY = height, maxY = 0
            stack.append(start)
            visited[start] = true
            while let i = stack.popLast() {
                members.append(i)
                let x = i % width, y = i / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                if x > 0, isInk[i - 1], !visited[i - 1] { visited[i - 1] = true; stack.append(i - 1) }
                if x < width - 1, isInk[i + 1], !visited[i + 1] { visited[i + 1] = true; stack.append(i + 1) }
                if y > 0, isInk[i - width], !visited[i - width] { visited[i - width] = true; stack.append(i - width) }
                if y < height - 1, isInk[i + width], !visited[i + width] { visited[i + width] = true; stack.append(i + width) }
            }
            let box = (maxX - minX + 1) * (maxY - minY + 1)
            guard members.count >= 64, Double(members.count) / Double(box) >= filledShapeMinFill else { continue }
            var counters = 0
            pixels.bytes.withUnsafeBufferPointer { bytes in
                for y in minY...maxY {
                    for x in minX...maxX {
                        let i = y * width + x
                        if !isInk[i], Int(bytes[i * 4 + 3]) >= coreInkMinAlpha { counters += 1 }
                    }
                }
            }
            guard Double(counters) / Double(box) >= filledShapeMinCounter else { continue }
            for i in members { kept[i] = true }
            keptAny = true
        }
        return keptAny ? kept : nil
    }

    struct Analysis: @unchecked Sendable {
        let cgImage: CGImage
        let pixels: ChannelLogoPixels
        let darkShare: (share: Double, seeThrough: Bool)?
        let lightShare: (share: Double, seeThrough: Bool)?
        let isQuality: Bool
        let filledDark: [Bool]?
        let filledLight: [Bool]?
        var cost: Int { pixels.bytes.count }
    }

    static func analyze(data: Data) -> Analysis? {
        guard let stripped = strippingBackground(data) else { return nil }
        return Analysis(
            cgImage: stripped.image, pixels: stripped.pixels,
            darkShare: inkShare(stripped.pixels, theme: .dark), lightShare: inkShare(stripped.pixels, theme: .light),
            isQuality: stripped.originalSeeThrough >= minimumOriginalSeeThroughShare && isQualityIcon(stripped.pixels),
            filledDark: filledShapePixels(stripped.pixels, theme: .dark),
            filledLight: filledShapePixels(stripped.pixels, theme: .light))
    }

    static func chosenNetworkVariant(among candidates: [Prepared]) -> Prepared? {
        var best: Prepared?
        for candidate in candidates where best == nil || candidate.readableShare > best!.readableShare + 0.0001 { best = candidate }
        guard var chosen = best else { return nil }
        chosen.needsTextFallback = false
        return chosen
    }

    static func prepare(
        data: Data, providerRequestsDarkBackground: Bool, whitensMixedInk: Bool = true, theme: Theme = .dark
    ) -> Prepared? {
        guard let analysis = analyze(data: data) else { return nil }
        return prepare(analysis: analysis, providerRequestsDarkBackground: providerRequestsDarkBackground,
                       whitensMixedInk: whitensMixedInk, theme: theme)
    }

    static func prepare(
        analysis: Analysis, providerRequestsDarkBackground: Bool, whitensMixedInk: Bool = true, theme: Theme = .dark
    ) -> Prepared {
        var cgImage = analysis.cgImage
        var pixels = analysis.pixels
        let filled = theme == .dark ? analysis.filledDark : analysis.filledLight
        var treatment = treatment(for: theme == .dark ? analysis.darkShare : analysis.lightShare)
        if treatment == .whole, filled != nil { treatment = .inkOnly }
        let dark = theme == .dark && (providerRequestsDarkBackground || treatment == .whole)
        if !dark, whitensMixedInk, treatment != .unchanged {
            let whitened = whiteningDarkInk(pixels, theme: theme, protecting: filled)
            if let image = makeImage(whitened) {
                cgImage = image
                pixels = whitened
            }
        }
        var readable = readableShare(pixels, silhouette: dark, theme: theme)
        var silhouette = dark
        if analysis.isQuality, readable < minimumReadableInkShare {
            let rescued = contrastRescued(analysis.pixels, filled: filled, theme: theme)
            let rescuedReadable = readableShare(rescued, silhouette: false, theme: theme)
            if rescuedReadable >= minimumReadableInkShare, let image = makeImage(rescued) {
                cgImage = image
                pixels = rescued
                readable = rescuedReadable
                silhouette = false
            }
        }
        var result = cgImage
        if let trim = trimRect(pixels),
           let cropped = cgImage.cropping(to: CGRect(x: trim.x, y: trim.y, width: trim.width, height: trim.height)) {
            result = cropped
        }
        return Prepared(
            image: UIImage(cgImage: result),
            aspect: Double(result.width) / Double(result.height),
            isDark: silhouette,
            isLowQuality: max(result.width, result.height) < lowQualityLongSide,
            readableShare: readable,
            needsTextFallback: !analysis.isQuality || readable < minimumReadableInkShare,
            inkFill: inkFill(pixels)
        )
    }

    static func contrastRescued(_ pixels: ChannelLogoPixels, filled: [Bool]?, theme: Theme) -> ChannelLogoPixels {
        let width = pixels.width, height = pixels.height
        let row = theme == .dark ? darkRowRGB : lightRowRGB
        let rowL = relativeLuminance(row.0, row.1, row.2)
        let ink: (UInt8, UInt8, UInt8) = theme == .dark ? (255, 255, 255) : lightThemeInk
        var knockedOut = [Bool](repeating: false, count: width * height)
        if let filled {
            var visited = [Bool](repeating: false, count: filled.count)
            var stack: [Int] = []
            for start in 0..<filled.count where filled[start] && !visited[start] {
                var minX = width, maxX = 0, minY = height, maxY = 0
                stack.append(start)
                visited[start] = true
                while let i = stack.popLast() {
                    let x = i % width, y = i / width
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    for n in [x > 0 ? i - 1 : -1, x < width - 1 ? i + 1 : -1, y > 0 ? i - width : -1, y < height - 1 ? i + width : -1]
                    where n >= 0 && filled[n] && !visited[n] {
                        visited[n] = true
                        stack.append(n)
                    }
                }
                for y in minY...maxY { for x in minX...maxX where !filled[y * width + x] { knockedOut[y * width + x] = true } }
            }
        }
        var bytes = pixels.bytes
        for i in 0..<(width * height) {
            let b = i * 4
            guard bytes[b + 3] > 0 else { continue }
            if knockedOut[i] {
                bytes[b] = 0; bytes[b + 1] = 0; bytes[b + 2] = 0; bytes[b + 3] = 0
                continue
            }
            let l = relativeLuminance(Double(bytes[b]), Double(bytes[b + 1]), Double(bytes[b + 2]))
            let ratio = (max(l, rowL) + 0.05) / (min(l, rowL) + 0.05)
            if filled?[i] == true || ratio < minimumInkContrast {
                bytes[b] = ink.0; bytes[b + 1] = ink.1; bytes[b + 2] = ink.2
            }
        }
        return ChannelLogoPixels(width: width, height: height, bytes: bytes) ?? pixels
    }

    static let maximumPixelSize = 1_024

    private static let backgroundClearDistanceSquared = 45 * 45
    private static let backgroundKeepDistanceSquared = 120 * 120
    private static let backgroundEdgeShare = 0.4

    static func removingEdgeBackground(_ pixels: ChannelLogoPixels) -> ChannelLogoPixels? {
        let width = pixels.width, height = pixels.height
        guard width > 2, height > 2 else { return nil }
        let edge: [Int] = (0..<width).flatMap { [$0, (height - 1) * width + $0] }
            + (1..<(height - 1)).flatMap { [$0 * width, $0 * width + width - 1] }
        var bins: [Int: (count: Int, r: Int, g: Int, b: Int)] = [:]
        for index in edge {
            let o = index * 4
            let key = Int(pixels.bytes[o] >> 4) << 8 | Int(pixels.bytes[o + 1] >> 4) << 4 | Int(pixels.bytes[o + 2] >> 4)
            var bin = bins[key] ?? (0, 0, 0, 0)
            bin.count += 1
            bin.r += Int(pixels.bytes[o]); bin.g += Int(pixels.bytes[o + 1]); bin.b += Int(pixels.bytes[o + 2])
            bins[key] = bin
        }
        guard let best = bins.values.max(by: { $0.count < $1.count }),
              Double(best.count) >= backgroundEdgeShare * Double(edge.count) else { return nil }
        let bg = (r: best.r / best.count, g: best.g / best.count, b: best.b / best.count)
        func distance(_ index: Int) -> Int {
            let o = index * 4
            let dr = Int(pixels.bytes[o]) - bg.r, dg = Int(pixels.bytes[o + 1]) - bg.g, db = Int(pixels.bytes[o + 2]) - bg.b
            return dr * dr + dg * dg + db * db
        }
        var cleared = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        for index in edge where distance(index) <= backgroundClearDistanceSquared && !cleared[index] {
            cleared[index] = true
            stack.append(index)
        }
        while let index = stack.popLast() {
            let x = index % width, y = index / width
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
            where nx >= 0 && ny >= 0 && nx < width && ny < height {
                let next = ny * width + nx
                if !cleared[next], distance(next) <= backgroundClearDistanceSquared {
                    cleared[next] = true
                    stack.append(next)
                }
            }
        }
        var bytes = pixels.bytes
        var removed = 0
        for index in 0..<(width * height) {
            let o = index * 4
            if cleared[index] {
                bytes[o] = 0; bytes[o + 1] = 0; bytes[o + 2] = 0; bytes[o + 3] = 0
                removed += 1
                continue
            }
            let x = index % width, y = index / width
            let touches = [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains { nx, ny in
                nx >= 0 && ny >= 0 && nx < width && ny < height && cleared[ny * width + nx]
            }
            let d = distance(index)
            if touches, d < backgroundKeepDistanceSquared {
                let t = Double(d - backgroundClearDistanceSquared)
                    / Double(backgroundKeepDistanceSquared - backgroundClearDistanceSquared)
                bytes[o + 3] = UInt8(max(0, min(255, (t * 255).rounded())))
            }
        }
        guard removed > 0, removed * 20 < width * height * 19 else { return nil }
        return ChannelLogoPixels(width: width, height: height, bytes: bytes)
    }

    static func makeImage(_ pixels: ChannelLogoPixels) -> CGImage? {
        var premultiplied = pixels.bytes
        var index = 0
        while index < premultiplied.count {
            let alpha = Int(premultiplied[index + 3])
            if alpha < 255 {
                for channel in 0..<3 {
                    premultiplied[index + channel] = UInt8((Int(premultiplied[index + channel]) * alpha + 127) / 255)
                }
            }
            index += 4
        }
        return premultiplied.withUnsafeMutableBytes { raw -> CGImage? in
            CGContext(
                data: raw.baseAddress, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(
            data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
        ) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longestSide = max(
            (properties?[kCGImagePropertyPixelWidth] as? Int) ?? 0,
            (properties?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        )
        if longestSide > maximumPixelSize {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func rgbaPixels(_ image: CGImage) -> ChannelLogoPixels? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var index = 0
        while index < bytes.count {
            let alpha = Int(bytes[index + 3])
            if alpha > 0, alpha < 255 {
                for channel in 0..<3 {
                    bytes[index + channel] = UInt8(min(255, (Int(bytes[index + channel]) * 255 + alpha / 2) / alpha))
                }
            }
            index += 4
        }
        return ChannelLogoPixels(width: width, height: height, bytes: bytes)
    }
}

actor ChannelLogoExtractionLoader {
    static let shared = ChannelLogoExtractionLoader()

    static let maximumConcurrentPrepares = 3

    private struct Key: Hashable {
        let url: URL
        let providerRequestsDarkBackground: Bool
        let theme: ChannelLogoExtraction.Theme
    }

    private final class Entry {
        let prepared: ChannelLogoExtraction.Prepared
        init(_ prepared: ChannelLogoExtraction.Prepared) { self.prepared = prepared }
    }

    private final class AnalysisEntry {
        let analysis: ChannelLogoExtraction.Analysis
        init(_ analysis: ChannelLogoExtraction.Analysis) { self.analysis = analysis }
    }

    private static let memo: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 800
        return cache
    }()

    private static let analyses: NSCache<NSString, AnalysisEntry> = {
        let cache = NSCache<NSString, AnalysisEntry>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 200
        return cache
    }()

    private var inFlight: [Key: Task<ChannelLogoExtraction.Prepared?, Never>] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    nonisolated(unsafe) static var decodeCount = 0
    nonisolated(unsafe) static var peakConcurrency = 0
    nonisolated(unsafe) static var preparedCount = 0

    private static func memoKey(_ url: URL, _ dark: Bool, _ theme: ChannelLogoExtraction.Theme) -> NSString {
        "\(dark ? 1 : 0)|\(theme.rawValue)|\(url.absoluteString)" as NSString
    }

    nonisolated static func cached(
        url: URL, providerRequestsDarkBackground: Bool, theme: ChannelLogoExtraction.Theme = .dark
    ) -> ChannelLogoExtraction.Prepared? {
        memo.object(forKey: memoKey(url, providerRequestsDarkBackground, theme))?.prepared
    }

    nonisolated static func seed(
        _ prepared: ChannelLogoExtraction.Prepared, url: URL, providerRequestsDarkBackground: Bool, theme: ChannelLogoExtraction.Theme
    ) {
        memo.setObject(Entry(prepared), forKey: memoKey(url, providerRequestsDarkBackground, theme))
    }

    private func storedPrepared(_ key: String) async -> ChannelLogoExtraction.Prepared? {
        await acquire()
        let stored = await Task.detached(priority: .userInitiated) { PreparedChannelLogoStore.load(key: key) }.value
        release()
        return stored
    }

    private func acquire() async {
        if running < Self.maximumConcurrentPrepares { running += 1; Self.peakConcurrency = max(Self.peakConcurrency, running); return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    private func analysis(for url: URL) async -> ChannelLogoExtraction.Analysis? {
        let key = url.absoluteString as NSString
        if let hit = Self.analyses.object(forKey: key) { return hit.analysis }
        guard let data = await LiveTVLogoImageStore.shared.data(for: url) else { return nil }
        await acquire()
        let analysed = await Task.detached(priority: .userInitiated) { () -> ChannelLogoExtraction.Analysis? in
            Self.decodeCount += 1
            return ChannelLogoExtraction.analyze(data: data)
        }.value
        release()
        if let analysed { Self.analyses.setObject(AnalysisEntry(analysed), forKey: key, cost: analysed.cost) }
        return analysed
    }

    func prepared(
        url: URL, providerRequestsDarkBackground: Bool, theme: ChannelLogoExtraction.Theme = .dark
    ) async -> ChannelLogoExtraction.Prepared? {
        if let variants = LiveTVNetworkLogoRegistry.shared.variants(for: url) {
            return await preparedNetworkLogo(url: url, variants: variants, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
        }
        return await preparedLogo(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
    }

    private func preparedNetworkLogo(
        url: URL, variants: [URL], providerRequestsDarkBackground: Bool, theme: ChannelLogoExtraction.Theme
    ) async -> ChannelLogoExtraction.Prepared? {
        if let hit = Self.cached(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme) { return hit }
        let storeKey = PreparedChannelLogoStore.key(
            url: url, variants: variants, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
        if let stored = await storedPrepared(storeKey) {
            Self.memo.setObject(Entry(stored), forKey: Self.memoKey(url, providerRequestsDarkBackground, theme))
            return stored
        }
        var candidates: [ChannelLogoExtraction.Prepared] = []
        for variant in variants.prefix(5) {
            guard let candidate = await preparedLogo(
                url: variant, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme, memoise: false)
            else { continue }
            candidates.append(candidate)
        }
        guard let chosen = ChannelLogoExtraction.chosenNetworkVariant(among: candidates) else { return nil }
        #if DEBUG
        if chosen.readableShare < ChannelLogoExtraction.minimumReadableInkShare {
            let logger = Logger(subsystem: "com.plozz.app", category: "channelLogo")
            logger.debug("LIVE_TV event=networkLogoLowContrast share=\(Int(chosen.readableShare * 100)) theme=\(theme.rawValue, privacy: .public)")
        }
        #endif
        Self.memo.setObject(Entry(chosen), forKey: Self.memoKey(url, providerRequestsDarkBackground, theme))
        PreparedChannelLogoStore.save(chosen, key: storeKey)
        return chosen
    }

    private func preparedLogo(
        url: URL, providerRequestsDarkBackground: Bool, theme: ChannelLogoExtraction.Theme, memoise: Bool = true
    ) async -> ChannelLogoExtraction.Prepared? {
        if let hit = Self.cached(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme) {
            return hit
        }
        let key = Key(url: url, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
        let task: Task<ChannelLogoExtraction.Prepared?, Never>
        if let running = inFlight[key] {
            task = running
        } else {
            task = Task { [self] in
                let storeKey = PreparedChannelLogoStore.key(
                    url: url, variants: nil, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
                if memoise, let stored = await storedPrepared(storeKey) { return stored }
                guard let analysis = await analysis(for: url) else { return nil }
                await acquire()
                let result = await Task.detached(priority: .userInitiated) {
                    Self.preparedCount += 1
                    return ChannelLogoExtraction.prepare(
                        analysis: analysis, providerRequestsDarkBackground: providerRequestsDarkBackground, theme: theme)
                }.value
                release()
                if memoise { PreparedChannelLogoStore.save(result, key: storeKey) }
                return result
            }
            inFlight[key] = task
        }
        let result = await task.value
        inFlight[key] = nil
        if let result, memoise {
            Self.memo.setObject(Entry(result), forKey: Self.memoKey(url, providerRequestsDarkBackground, theme))
        }
        return result
    }
}
#endif
