import Foundation
import CryptoKit
import os

#if canImport(UIKit)
import UIKit
#endif

/// tvOS draws native Top Shelf progress only on landscape cards, so posters need the bar in the
/// artwork.
public enum TopShelfPosterComposer {
    public static func selectedPosterURL(
        id: String, data: Data, progress: Double?, chip: String?
    ) -> URL? {
        #if canImport(UIKit)
        guard !Task.isCancelled, let directory = TopShelfStore.artworkDirectoryURL,
              let image = UIImage(data: data) else { return nil }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let bucket = Int(((progress ?? 0) * 100).rounded())
        let chipKey = chip.map { String(fnv1a($0), radix: 16) } ?? "n"
        let destination = directory.appendingPathComponent(
            "\(sanitize(id))_\(bucket)_\(digest)_\(chipKey)_v\(barStyleGeneration).png"
        )
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        let output: Data?
        if let progress, progress > 0.01, progress < 0.99 {
            output = render(base: image, progress: CGFloat(progress), chip: chip)
        } else {
            output = image.pngData()
        }
        guard let output, !Task.isCancelled else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try output.write(to: destination, options: .atomic)
            return destination
        } catch {
            Logger(subsystem: "com.thatcube.Plozz", category: "TopShelf")
                .error("Unable to save selected Top Shelf artwork: \(String(describing: error))")
            return nil
        }
        #else
        return nil
        #endif
    }

    static let barStyleGeneration = 5

    enum Bar {
        static let chipBarWidthFraction: CGFloat = 56.0 / 280.0
        static let chipBarHeightFraction: CGFloat = 8.0 / 280.0
        static let chipFontFraction: CGFloat = 24.0 / 280.0
        static let chipInsetFraction: CGFloat = 18.0 / 280.0
        static let chipHorizontalInsetFraction: CGFloat = 0.09

        static let heightFraction: CGFloat = 12.0 / 280.0
        static let insetFraction: CGFloat = 22.0 / 280.0
        static let scrimFraction: CGFloat = (12.0 * 8.5) / 280.0
        static let shadowBlurFraction: CGFloat = (12.0 * 0.25) / 280.0
        static let fillWhite: CGFloat = 0.72
        static let trackAlpha: CGFloat = 0.24
    }

    public static func compositedPosterURL(
        id: String,
        posterURL: URL,
        progress: Double,
        chip: String? = nil  // l10n:content — pre-formatted episode/remaining label
    ) async -> URL? {
        #if canImport(UIKit)
        guard progress > 0.01, progress < 0.99 else { return nil }
        guard let directory = TopShelfStore.artworkDirectoryURL else { return nil }

        let bucket = Int((progress * 100).rounded())
        let artKey = String(fnv1a(posterURL.absoluteString), radix: 16)
        let chipKey = chip.map { String(fnv1a($0), radix: 16) } ?? "n"
        let fileName = "\(sanitize(id))_\(bucket)_\(artKey)_\(chipKey)_v\(barStyleGeneration).png"
        let destination = directory.appendingPathComponent(fileName)

        if FileManager.default.fileExists(atPath: destination.path) {
            return destination
        }

        guard let base = await loadImage(from: posterURL) else { return nil }
        guard let data = render(base: base, progress: CGFloat(progress), chip: chip) else { return nil }

        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    public static func placeholderPosterURL(
        id: String,
        title: String,  // l10n:content — media title, drawn onto the placeholder poster via Core Graphics
        progress: Double?
    ) -> URL? {
        #if canImport(UIKit)
        guard let directory = TopShelfStore.artworkDirectoryURL else { return nil }

        let barProgress: CGFloat? = progress.flatMap {
            ($0 > 0.01 && $0 < 0.99) ? CGFloat($0) : nil
        }
        let bucketPart = barProgress.map { String(Int(($0 * 100).rounded())) } ?? "none"
        let titleKey = String(fnv1a("ph|" + title), radix: 16)
        let fileName = "\(sanitize(id))_ph_\(bucketPart)_\(titleKey)_v\(barStyleGeneration).png"
        let destination = directory.appendingPathComponent(fileName)

        if FileManager.default.fileExists(atPath: destination.path) {
            return destination
        }

        guard let data = renderPlaceholder(title: title, progress: barProgress) else { return nil }

        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try data.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    #if canImport(UIKit)
    private static func loadImage(from url: URL) async -> UIImage? {
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            return UIImage(data: data)
        } catch {
            return nil
        }
    }

    private static func render(base: UIImage, progress: CGFloat, chip: String? = nil) -> Data? {  // l10n:content — pre-formatted label drawn via Core Graphics
        let size = base.size
        guard size.width > 0, size.height > 0 else { return nil }

        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.pngData { context in
            base.draw(in: CGRect(origin: .zero, size: size))
            drawScrim(in: context.cgContext, size: size)
            drawResumeChip(in: context.cgContext, size: size, progress: progress, chip: chip)
        }
    }

    private static func renderPlaceholder(title: String, progress: CGFloat?) -> Data? {  // l10n:content — media title, drawn onto the placeholder poster via Core Graphics
        let size = CGSize(width: 400, height: 600)
        let width = size.width
        let height = size.height

        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.pngData { context in
            let cg = context.cgContext

            UIColor(white: 0.14, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            let glyphColor = UIColor(white: 1, alpha: 0.55)
            let symbolConfig = UIImage.SymbolConfiguration(pointSize: width * 0.16, weight: .regular)
            if let symbol = UIImage(systemName: "play.rectangle", withConfiguration: symbolConfig)?
                .withTintColor(glyphColor, renderingMode: .alwaysOriginal) {
                let glyphSize = symbol.size
                symbol.draw(in: CGRect(
                    x: (width - glyphSize.width) / 2,
                    y: height * 0.34 - glyphSize.height / 2,
                    width: glyphSize.width,
                    height: glyphSize.height
                ))
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            paragraph.lineBreakMode = .byTruncatingTail
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: width * 0.075, weight: .semibold),
                .foregroundColor: UIColor(white: 1, alpha: 0.9),
                .paragraphStyle: paragraph,
            ]
            let textRect = CGRect(x: width * 0.1, y: height * 0.44, width: width * 0.8, height: height * 0.26)
            (title as NSString).draw(
                with: textRect,
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                attributes: attributes,
                context: nil
            )

            if let progress {
                drawProgressBar(in: cg, size: size, progress: progress)
            }
        }
    }

    private static func drawResumeChip(  // l10n:content — pre-formatted label drawn via Core Graphics
        in cg: CGContext,
        size: CGSize,
        progress: CGFloat,
        chip: String?
    ) {
        let width = size.width
        let height = size.height
        let inset = width * Bar.chipInsetFraction
        let horizontalInset = width * Bar.chipHorizontalInsetFraction
        let barWidth = width * Bar.chipBarWidthFraction
        let barHeight = width * Bar.chipBarHeightFraction
        let fontSize = width * Bar.chipFontFraction
        let spacing = inset * 0.5

        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let textColor = UIColor.white
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: fontSize * 0.82, weight: .bold)
        let glyph = UIImage(systemName: "play.fill", withConfiguration: symbolConfig)?
            .withTintColor(textColor, renderingMode: .alwaysOriginal)
        let glyphWidth = glyph?.size.width ?? 0
        let glyphHeight = glyph?.size.height ?? 0

        let text = (chip?.isEmpty == false) ? chip : nil
        let textSize = text.map { ($0 as NSString).size(withAttributes: attributes) } ?? .zero

        let rowHeight = max(max(glyphHeight, barHeight), textSize.height)
        let descender = text == nil ? 0 : abs(font.descender)
        let rowBottom = height - inset + descender
        let rowTop = rowBottom - rowHeight
        func centreY(_ elementHeight: CGFloat) -> CGFloat {
            rowTop + (rowHeight - elementHeight) / 2
        }

        cg.saveGState()
        cg.setShadow(
            offset: .zero,
            blur: width * Bar.shadowBlurFraction * 3,
            color: UIColor.black.withAlphaComponent(0.85).cgColor
        )

        var x = horizontalInset
        if let glyph {
            glyph.draw(in: CGRect(x: x, y: centreY(glyphHeight), width: glyphWidth, height: glyphHeight))
            x += glyphWidth + spacing
        }

        let radius = barHeight / 2
        let barRect = CGRect(x: x, y: centreY(barHeight), width: barWidth, height: barHeight)
        UIColor.white.withAlphaComponent(Bar.trackAlpha).setFill()
        UIBezierPath(roundedRect: barRect, cornerRadius: radius).fill()
        let fillWidth = min(barWidth, max(barHeight, barWidth * progress))
        UIColor(white: Bar.fillWhite, alpha: 1).setFill()
        UIBezierPath(
            roundedRect: CGRect(x: x, y: barRect.minY, width: fillWidth, height: barHeight),
            cornerRadius: radius
        ).fill()
        x += barWidth + spacing

        if let text {
            let available = max(0, width - horizontalInset - x)
            (text as NSString).draw(
                in: CGRect(x: x, y: centreY(textSize.height), width: available, height: textSize.height),
                withAttributes: attributes
            )
        }
        cg.restoreGState()
    }

    private static func drawScrim(in cg: CGContext, size: CGSize) {
        let width = size.width
        let height = size.height
        let scrimHeight = width * Bar.scrimFraction
        let scrimRect = CGRect(x: 0, y: height - scrimHeight, width: width, height: scrimHeight)
        cg.saveGState()
        cg.clip(to: scrimRect)
        let space = CGColorSpaceCreateDeviceRGB()
        let colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.75).cgColor,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: scrimRect.minY),
                end: CGPoint(x: 0, y: scrimRect.maxY),
                options: []
            )
        }
        cg.restoreGState()
    }

    private static func drawProgressBar(in cg: CGContext, size: CGSize, progress: CGFloat) {
        let width = size.width
        let height = size.height
        let barHeight = width * Bar.heightFraction
        let inset = width * Bar.insetFraction
        let scrimHeight = width * Bar.scrimFraction
        let shadowBlur = width * Bar.shadowBlurFraction
        let trackWidth = max(0, width - inset * 2)
        let barTop = height - inset - barHeight
        let fillWidth = min(trackWidth, max(barHeight, trackWidth * progress))

        let scrimRect = CGRect(x: 0, y: height - scrimHeight, width: width, height: scrimHeight)
        cg.saveGState()
        cg.clip(to: scrimRect)
        let space = CGColorSpaceCreateDeviceRGB()
        let scrimColors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(0.6).cgColor,
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: scrimColors, locations: [0, 1]) {
            cg.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: scrimRect.minY),
                end: CGPoint(x: 0, y: scrimRect.maxY),
                options: []
            )
        }
        cg.restoreGState()

        let radius = barHeight / 2

        let trackRect = CGRect(x: inset, y: barTop, width: trackWidth, height: barHeight)
        UIColor.white.withAlphaComponent(Bar.trackAlpha).setFill()
        UIBezierPath(roundedRect: trackRect, cornerRadius: radius).fill()

        let fillRect = CGRect(x: inset, y: barTop, width: fillWidth, height: barHeight)
        cg.saveGState()
        cg.setShadow(
            offset: .zero,
            blur: shadowBlur,
            color: UIColor.black.withAlphaComponent(0.35).cgColor
        )
        UIColor(white: Bar.fillWhite, alpha: 1).setFill()
        UIBezierPath(roundedRect: fillRect, cornerRadius: radius).fill()
        cg.restoreGState()
    }
    #endif

    private static func sanitize(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let mapped = id.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        return String(mapped)
    }

    private static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x1000_0000_01b3
        }
        return hash
    }
}
