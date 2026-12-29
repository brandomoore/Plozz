#if os(tvOS)
import CoreModels
import CoreNetworking
import os
import SwiftUI
import UIKit

private struct CompositedLibraryPostersKey: EnvironmentKey {
    static var defaultValue: Bool {
        #if DEBUG
        !ProcessInfo.processInfo.arguments.contains("--original-library-posters")
        #else
        true
        #endif
    }
}

extension EnvironmentValues {
    var compositedLibraryPosters: Bool {
        get { self[CompositedLibraryPostersKey.self] }
        set { self[CompositedLibraryPostersKey.self] = newValue }
    }
}

struct NativePosterArtworkBackground: Equatable {
    var dimming: CGFloat = 0
    var scrim: MediaArtworkChromeScrim?
}

enum NativePosterOverlayPlacement {
    case croppedCount, floating
}

struct NativePosterOverlay {
    let image: UIImage
    let placement: NativePosterOverlayPlacement
    let layoutDirection: LayoutDirection
}

@MainActor
enum NativePosterArtworkBitmap {
    #if DEBUG
    nonisolated private static let compositionCounter = OSAllocatedUnfairLock(initialState: (total: 0, main: 0))
    static var compositionCounts: (total: Int, main: Int) { compositionCounter.withLock { $0 } }
    #endif
    struct IndicatorKey: Equatable, Sendable {
        struct Inputs: Equatable, Sendable {
            let indicators: NativePosterIndicators
            let metrics: PlozzMetrics
            let watchIndicator: WatchStatusIndicator
            let watchIndicatorColor: WatchIndicatorColor
            let episodeCountStyle: EpisodeCountBadgeStyle
            let showsEpisodeCount: Bool
            let showsProgressBars: Bool
            let seerConnected: Bool
            let locale: Locale
            let layoutDirection: LayoutDirection
            let colorScheme: ColorScheme
            let contrast: ColorSchemeContrast
            let dynamicTypeSize: DynamicTypeSize
            let legibilityWeight: LegibilityWeight?
            let layer: NativePosterIndicatorLayer
        }

        let inputs: NativePosterIndicators
        let metrics: PlozzMetrics
        let palette: ThemePalette
        let watchIndicator: WatchStatusIndicator
        let watchIndicatorColor: WatchIndicatorColor
        let episodeCountStyle: EpisodeCountBadgeStyle
        let showsEpisodeCount: Bool
        let showsProgressBars: Bool
        let seerConnected: Bool
        let locale: Locale
        let layoutDirection: LayoutDirection
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?
        let layer: NativePosterIndicatorLayer

        var renderInputs: Inputs {
            Inputs(
                indicators: inputs,
                metrics: metrics,
                watchIndicator: watchIndicator,
                watchIndicatorColor: watchIndicatorColor,
                episodeCountStyle: episodeCountStyle,
                showsEpisodeCount: showsEpisodeCount,
                showsProgressBars: showsProgressBars,
                seerConnected: seerConnected,
                locale: locale,
                layoutDirection: layoutDirection,
                colorScheme: colorScheme,
                contrast: contrast,
                dynamicTypeSize: dynamicTypeSize,
                legibilityWeight: legibilityWeight,
                layer: layer
            )
        }

        private enum RenderedInputs: Equatable {
            case complete(NativePosterIndicators)
            case foreground(MediaPlaybackIndicatorPresentation.Status?, inset: CGFloat, cornerRadius: CGFloat?)
        }

        private var renderedInputs: RenderedInputs {
            guard layer == .foreground, case .playback(let inputs) = inputs else {
                return .complete(inputs)
            }
            // Progress, downloads and bottom scrims are not drawn in this layer.
            return .foreground(status, inset: inputs.badgeInset, cornerRadius: inputs.artworkCornerRadius)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.renderedInputs == rhs.renderedInputs
                && lhs.metrics == rhs.metrics && lhs.palette == rhs.palette
                && lhs.watchIndicator == rhs.watchIndicator && lhs.watchIndicatorColor == rhs.watchIndicatorColor
                && lhs.showsEpisodeCount == rhs.showsEpisodeCount
                && (lhs.layer == .foreground || lhs.showsProgressBars == rhs.showsProgressBars)
                && lhs.episodeCountStyle == rhs.episodeCountStyle
                && lhs.seerConnected == rhs.seerConnected && lhs.locale == rhs.locale
                && lhs.layoutDirection == rhs.layoutDirection && lhs.colorScheme == rhs.colorScheme
                && lhs.contrast == rhs.contrast && lhs.dynamicTypeSize == rhs.dynamicTypeSize
                && lhs.legibilityWeight == rhs.legibilityWeight && lhs.layer == rhs.layer
        }

        init(
            _ indicators: NativePosterIndicators, environment: EnvironmentValues,
            layer: NativePosterIndicatorLayer = .combined
        ) {
            inputs = indicators
            metrics = environment.plozzMetrics
            palette = environment.themePalette
            watchIndicator = environment.plozzWatchStatusIndicator
            watchIndicatorColor = environment.plozzWatchIndicatorColor
            episodeCountStyle = environment.plozzEpisodeCountBadgeStyle
            showsEpisodeCount = environment.plozzShowsUnwatchedEpisodeCount
            showsProgressBars = environment.plozzShowsProgressBars
            seerConnected = environment.plozzSeerConnected
            locale = environment.locale
            layoutDirection = environment.layoutDirection
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
            self.layer = layer
        }

        private var status: MediaPlaybackIndicatorPresentation.Status? {
            guard case .playback(let inputs) = inputs, inputs.rendersStatus else { return nil }
            return MediaPlaybackIndicatorPresentation.status(
                for: inputs.playback, hidesStatus: inputs.hidesStatus, indicator: watchIndicator,
                showsEpisodeCount: showsEpisodeCount, seerConnected: seerConnected
            )
        }

        var overlayPlacement: NativePosterOverlayPlacement? {
            switch status {
            case .episodeCount:
                return episodeCountStyle == .attached ? .croppedCount : .floating
            case .library, .watched:
                return .floating
            case .unwatched, nil:
                return nil
            }
        }
    }

    static let placeholder: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image {
            UIColor.darkGray.setFill()
            $0.fill(bounds)
        }
    }()

    static func focusCrop(for size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        // Native rectangular focus trims about 2 source points horizontally.
        // Match the artwork aspect so top and trailing content keep equal clearance.
        return CGSize(width: 2, height: 2 * size.height / size.width)
    }

    private static var placeholders: [(key: String, image: UIImage, cost: Int)] = []
    private static var placeholderBytes = 0

    static func placeholder(size: CGSize, scale: CGFloat, clipsToArtwork: Bool = true) -> UIImage {
        guard clipsToArtwork else { return placeholder }
        let key = "\(size.width)x\(size.height)@\(scale)"
        if let index = placeholders.firstIndex(where: { $0.key == key }) {
            let entry = placeholders.remove(at: index)
            placeholders.append(entry)
            return entry.image
        }
        guard let image = image(
            source: nil, size: size, scale: scale,
            backgroundColor: .darkGray, clipsToArtwork: clipsToArtwork
        ) else { return placeholder }
        if let pixels = image.cgImage {
            let cost = pixels.bytesPerRow * pixels.height
            if cost <= 4 * 1024 * 1024 {
                _ = indicatorMemoryWarning
                while !placeholders.isEmpty && (placeholderBytes + cost > 4 * 1024 * 1024 || placeholders.count >= 8) {
                    placeholderBytes -= placeholders.removeFirst().cost
                }
                placeholders.append((key, image, cost))
                placeholderBytes += cost
            }
        }
        return image
    }

    private struct IndicatorEntry {
        let key: IndicatorKey
        let size: CGSize
        let scale: CGFloat
        let image: UIImage
        let cost: Int
    }

    private static var indicatorCache: [IndicatorEntry] = []
    private(set) static var indicatorBytes = 0
    private(set) static var indicatorPurges = 0
    static let indicatorByteLimit = ArtworkMemoryBudget.current.indicatorBytes
    static let indicatorCountLimit = ArtworkMemoryBudget.current.compositeCount
    static var indicatorCount: Int { indicatorCache.count }
    private static let indicatorMemoryWarning = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { _ in
        MainActor.assumeIsolated {
            indicatorCache.removeAll()
            indicatorBytes = 0
            indicatorPurges &+= 1
            placeholders.removeAll()
            placeholderBytes = 0
        }
    }

    private static func indicatorCacheIndex(key: IndicatorKey, size: CGSize, scale: CGFloat) -> Int? {
        indicatorCache.firstIndex { $0.key == key && $0.size == size && $0.scale == scale }
    }

    private static func cachedIndicatorImage(key: IndicatorKey, size: CGSize, scale: CGFloat) -> UIImage? {
        guard let index = indicatorCacheIndex(key: key, size: size, scale: scale) else { return nil }
        let entry = indicatorCache.remove(at: index)
        indicatorCache.append(entry)
        return entry.image
    }

    private static func storeIndicatorImage(_ image: UIImage, key: IndicatorKey, size: CGSize, scale: CGFloat) {
        if let index = indicatorCacheIndex(key: key, size: size, scale: scale) {
            indicatorBytes -= indicatorCache.remove(at: index).cost
        }
        guard let pixels = image.cgImage else { return }
        let (cost, overflow) = pixels.bytesPerRow.multipliedReportingOverflow(by: pixels.height)
        guard !overflow, cost <= indicatorByteLimit else { return }
        _ = indicatorMemoryWarning
        while !indicatorCache.isEmpty
            && (indicatorBytes + cost > indicatorByteLimit || indicatorCache.count >= indicatorCountLimit) {
            indicatorBytes -= indicatorCache.removeFirst().cost
        }
        indicatorCache.append(IndicatorEntry(key: key, size: size, scale: scale, image: image, cost: cost))
        indicatorBytes += cost
    }

    static func indicatorImage(key: IndicatorKey, size: CGSize, scale: CGFloat, environment: EnvironmentValues) -> UIImage? {
        if let cached = cachedIndicatorImage(key: key, size: size, scale: scale) {
            return cached
        }
        guard canRenderIndicator(size: size, scale: scale) else { return nil }
        let rendered = renderIndicator(key.renderInputs, size: size, scale: scale, palette: key.palette)
        guard rendered.cgImage != nil else {
            PlozzLog.app.error("Unable to render native poster indicators")
            return nil
        }
        storeIndicatorImage(rendered, key: key, size: size, scale: scale)
        return rendered
    }

    /// Renders poster indicators on the shared off-main composition queue and
    /// populates the same bounded indicator cache used by ``indicatorImage(key:size:scale:environment:)``.
    static func indicatorImageOffMain(
        key: IndicatorKey,
        size: CGSize,
        scale: CGFloat
    ) async -> UIImage? {
        if let cached = cachedIndicatorImage(key: key, size: size, scale: scale) {
            return cached
        }
        guard canRenderIndicator(size: size, scale: scale) else { return nil }
        _ = indicatorMemoryWarning
        let purgesBefore = indicatorPurges
        let inputs = key.renderInputs
        let palette = key.palette
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let rendered: UIImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                composeQueue.addOperation {
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let image = autoreleasepool {
                        renderIndicator(inputs, size: size, scale: scale, palette: palette)
                    }
                    continuation.resume(returning: cancelled.withLock { $0 } ? nil : image)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        guard !Task.isCancelled, let rendered, rendered.cgImage != nil else { return nil }
        if indicatorPurges == purgesBefore {
            storeIndicatorImage(rendered, key: key, size: size, scale: scale)
        }
        return rendered
    }

    private static func canRenderIndicator(size: CGSize, scale: CGFloat) -> Bool {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0 else {
            PlozzLog.app.error("Unable to render native poster indicators with invalid dimensions")
            return false
        }
        return true
    }

    /// Pure CoreGraphics indicator renderer: safe off the main thread, no
    /// SwiftUI `ImageRenderer` view graph.
    nonisolated static func renderIndicator(
        _ inputs: IndicatorKey.Inputs,
        size: CGSize,
        scale: CGFloat,
        palette: ThemePalette
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        format.opaque = false
        let isRTL = inputs.layoutDirection == .rightToLeft
        return UIGraphicsImageRenderer(size: size, format: format).image { rendererContext in
            let cg = rendererContext.cgContext
            if size.width > 0, size.height > 0, scale > 0 {
                cg.scaleBy(
                    x: ceil(size.width * scale) / (size.width * scale),
                    y: ceil(size.height * scale) / (size.height * scale)
                )
            }
            switch inputs.indicators {
            case .playback(let bitmapInputs):
                drawPlaybackIndicators(bitmapInputs, inputs: inputs, size: size, isRTL: isRTL, in: cg)
            case let .episode(isWatched, hasProgress, isVisible, style, badgeSize, flagSize):
                guard isVisible else { return }
                let color = inputs.watchIndicatorColor
                if style == .watched, isWatched {
                    let inset = max(12, MediaWatchIndicatorStyle.floatingInset(for: badgeSize))
                    drawWatchedBadge(
                        size: badgeSize, inset: inset, canvasSize: size, isRTL: isRTL, color: color, in: cg
                    )
                } else if style == .unwatched, !isWatched, !hasProgress {
                    drawUnwatchedCornerFlag(size: flagSize, canvasSize: size, isRTL: isRTL, color: color, in: cg)
                }
            }
        }
    }

    nonisolated private static func drawPlaybackIndicators(
        _ bitmapInputs: MediaCardPlaybackIndicators.BitmapInputs,
        inputs: IndicatorKey.Inputs,
        size: CGSize,
        isRTL: Bool,
        in cg: CGContext
    ) {
        let status = MediaPlaybackIndicatorPresentation.status(
            for: bitmapInputs.playback,
            hidesStatus: bitmapInputs.hidesStatus,
            indicator: inputs.watchIndicator,
            showsEpisodeCount: inputs.showsEpisodeCount,
            seerConnected: inputs.seerConnected
        )
        let showsProgressBar = inputs.showsProgressBars
            && MediaPlaybackIndicatorPresentation.showsProgress(for: bitmapInputs.playback)
        var hasTopChrome = false
        if bitmapInputs.rendersStatus, case .library = status { hasTopChrome = true }
        let hasBottomChrome = bitmapInputs.rendersBottom
            && ((bitmapInputs.progressBarEnabled && showsProgressBar) || bitmapInputs.downloadState != nil)

        // 1. Scrim
        if inputs.layer != .foreground, bitmapInputs.rendersScrim, hasTopChrome || hasBottomChrome {
            let stops = MediaArtworkChromeScrim.gradientStops(top: hasTopChrome, bottom: hasBottomChrome)
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: stops.map { UIColor($0.color).cgColor } as CFArray,
                locations: stops.map(\.location)
            ) {
                cg.saveGState()
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: size.width / 2, y: 0),
                    end: CGPoint(x: size.width / 2, y: size.height),
                    options: []
                )
                cg.restoreGState()
            }
        }

        // 2. Top-trailing status indicator
        if bitmapInputs.rendersStatus, let status {
            let badgeSize = inputs.metrics.watchedBadgeSize
            let inset = max(bitmapInputs.badgeInset, MediaWatchIndicatorStyle.floatingInset(for: badgeSize))
            switch status {
            case .library(let mark):
                guard inputs.layer != .background else { break }
                let layout = inputs.metrics.posterLibraryMarkLayout(badgeInset: bitmapInputs.badgeInset)
                drawLibraryMark(
                    mark, size: layout.diameter, inset: layout.inset, canvasSize: size, isRTL: isRTL, in: cg
                )
            case .episodeCount(let count):
                drawEpisodeCountBadge(
                    count: count,
                    style: inputs.episodeCountStyle,
                    badgeSize: badgeSize,
                    cornerRadius: bitmapInputs.artworkCornerRadius ?? inputs.metrics.posterArtworkCornerRadius,
                    floatingInset: inset,
                    canvasSize: size,
                    isRTL: isRTL,
                    locale: inputs.locale,
                    legibilityWeight: inputs.legibilityWeight,
                    layer: inputs.layer,
                    in: cg
                )
            case .watched:
                guard inputs.layer != .background else { break }
                drawWatchedBadge(
                    size: badgeSize, inset: inset, canvasSize: size, isRTL: isRTL,
                    color: inputs.watchIndicatorColor, in: cg
                )
            case .unwatched:
                drawUnwatchedCornerFlag(
                    size: inputs.metrics.unwatchedFlagSize, canvasSize: size, isRTL: isRTL,
                    color: inputs.watchIndicatorColor, in: cg
                )
            }
        }

        guard inputs.layer != .foreground, bitmapInputs.rendersBottom else { return }

        // 3. Bottom progress bar
        if bitmapInputs.progressBarEnabled, showsProgressBar,
           let percentage = bitmapInputs.playback.playedPercentage {
            let progressHeight = bitmapInputs.progressHeight
            let leadingInset = bitmapInputs.progressHorizontalInset
            let trailingInset = bitmapInputs.downloadState != nil
                ? (leadingInset * 2 + inputs.metrics.resumeChipAccessorySize)
                : leadingInset
            let barWidth = max(0, size.width - leadingInset - trailingInset)
            if progressHeight > 0, barWidth > 0 {
                let barRect = CGRect(
                    x: isRTL ? trailingInset : leadingInset,
                    y: size.height - bitmapInputs.progressBottomInset - progressHeight,
                    width: barWidth,
                    height: progressHeight
                )
                let radius = progressHeight / 2
                fill(
                    UIBezierPath(roundedRect: barRect, cornerRadius: radius).cgPath,
                    UIColor(PlozzMediaChrome.track(isFocused: false)), in: cg
                )
                let fillWidth = min(barWidth, max(progressHeight, barWidth * CGFloat(percentage)))
                let fillRect = CGRect(
                    x: isRTL ? barRect.maxX - fillWidth : barRect.minX,
                    y: barRect.minY,
                    width: fillWidth,
                    height: progressHeight
                )
                fill(
                    UIBezierPath(roundedRect: fillRect, cornerRadius: radius).cgPath,
                    UIColor(PlozzMediaChrome.foreground(isFocused: false)),
                    shadow: (.zero, progressHeight * 0.25, 0.35), in: cg
                )
            }
        }

        // 4. Bottom-trailing download badge
        if let downloadState = bitmapInputs.downloadState {
            let badgeSize = inputs.metrics.resumeChipAccessorySize
            let trailingInset = bitmapInputs.progressHorizontalInset
            let bottomInset = max(
                0,
                bitmapInputs.progressBottomInset - (badgeSize - bitmapInputs.progressHeight) / 2
            )
            let rect = CGRect(
                x: isRTL ? trailingInset : size.width - trailingInset - badgeSize,
                y: size.height - bottomInset - badgeSize,
                width: badgeSize,
                height: badgeSize
            )
            drawDownloadBadge(state: downloadState, in: rect, cg: cg)
        }
    }

    /// Fills `path` in its own graphics state, optionally under a black drop shadow.
    nonisolated private static func fill(
        _ path: CGPath,
        _ color: UIColor,
        shadow: (offset: CGSize, blur: CGFloat, alpha: CGFloat)? = nil,
        in cg: CGContext
    ) {
        cg.saveGState()
        if let shadow {
            cg.setShadow(
                offset: shadow.offset, blur: shadow.blur,
                color: UIColor.black.withAlphaComponent(shadow.alpha).cgColor
            )
        }
        cg.setFillColor(color.cgColor)
        cg.addPath(path)
        cg.fillPath()
        cg.restoreGState()
    }

    nonisolated private static func stroke(_ path: CGPath, _ color: UIColor, width: CGFloat, in cg: CGContext) {
        cg.saveGState()
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(width)
        cg.addPath(path)
        cg.strokePath()
        cg.restoreGState()
    }

    nonisolated private static func topTrailingRect(
        width: CGFloat, height: CGFloat, inset: CGFloat, canvasSize: CGSize, isRTL: Bool
    ) -> CGRect {
        CGRect(x: isRTL ? inset : canvasSize.width - inset - width, y: inset, width: width, height: height)
    }

    nonisolated private static func centered(_ size: CGSize, in rect: CGRect) -> CGRect {
        CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    nonisolated private static func drawCentered(
        _ text: String, attributes: [NSAttributedString.Key: Any], in rect: CGRect
    ) {
        let string = text as NSString
        string.draw(in: centered(string.size(withAttributes: attributes), in: rect), withAttributes: attributes)
    }

    nonisolated private static func drawWatchedBadge(
        size badgeSize: CGFloat,
        inset: CGFloat,
        canvasSize: CGSize,
        isRTL: Bool,
        color: WatchIndicatorColor,
        in cg: CGContext
    ) {
        let scale = badgeSize / PlozzTheme.Metrics.watchedBadgeSize
        let rect = topTrailingRect(
            width: badgeSize, height: badgeSize, inset: inset, canvasSize: canvasSize, isRTL: isRTL
        )
        let circle = UIBezierPath(ovalIn: rect).cgPath
        fill(
            circle, UIColor(MediaWatchIndicatorStyle.fill(color)),
            shadow: (CGSize(width: 0, height: scale), 3 * scale, 0.2), in: cg
        )
        stroke(circle, UIColor(MediaWatchIndicatorStyle.edge), width: scale, in: cg)

        let config = UIImage.SymbolConfiguration(pointSize: badgeSize * 0.53, weight: .bold)
        if let symbol = UIImage(systemName: "checkmark", withConfiguration: config)?
            .withTintColor(UIColor(MediaWatchIndicatorStyle.foreground(color)), renderingMode: .alwaysOriginal) {
            symbol.draw(in: centered(symbol.size, in: rect))
        }
    }

    nonisolated private static func drawUnwatchedCornerFlag(
        size flagSize: CGFloat,
        canvasSize: CGSize,
        isRTL: Bool,
        color: WatchIndicatorColor,
        in cg: CGContext
    ) {
        let scale = flagSize / PlozzTheme.Metrics.unwatchedFlagSize
        let rect = topTrailingRect(width: flagSize, height: flagSize, inset: 0, canvasSize: canvasSize, isRTL: isRTL)
        let triangle = CGMutablePath()
        triangle.move(to: CGPoint(x: rect.minX, y: rect.minY))
        triangle.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        triangle.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        triangle.closeSubpath()
        fill(triangle, UIColor(MediaWatchIndicatorStyle.fill(color)), shadow: (.zero, 8 * scale, 0.28), in: cg)

        let diagonal = CGMutablePath()
        diagonal.move(to: CGPoint(x: rect.minX, y: rect.minY))
        diagonal.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        stroke(diagonal, UIColor.black.withAlphaComponent(0.3), width: scale, in: cg)
    }

    nonisolated private static func drawEpisodeCountBadge(
        count: Int,
        style: EpisodeCountBadgeStyle,
        badgeSize: CGFloat,
        cornerRadius: CGFloat,
        floatingInset: CGFloat,
        canvasSize: CGSize,
        isRTL: Bool,
        locale: Locale,
        legibilityWeight: LegibilityWeight?,
        layer: NativePosterIndicatorLayer,
        in cg: CGContext
    ) {
        let scale = badgeSize / PlozzTheme.Metrics.watchedBadgeSize
        let digits = count.formatted(.number.grouping(.never).locale(locale))
        let fontWeight: UIFont.Weight = legibilityWeight == .bold ? .heavy : .bold
        let baseFontSize = 24 * scale
        let baseFont = UIFont.monospacedDigitSystemFont(ofSize: baseFontSize, weight: fontWeight)
        let foreground = UIColor(MediaWatchIndicatorStyle.countForeground)

        switch style {
        case .floating:
            guard layer != .background else { return }
            let attributes: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: foreground]
            let measured = (digits as NSString).size(withAttributes: attributes)
            let rect = topTrailingRect(
                width: max(badgeSize, ceil(measured.width) + 24 * scale),
                height: max(badgeSize, ceil(measured.height)),
                inset: floatingInset, canvasSize: canvasSize, isRTL: isRTL
            )
            let pill = UIBezierPath(roundedRect: rect, cornerRadius: 11 * scale).cgPath
            fill(
                pill, UIColor(MediaWatchIndicatorStyle.countFill),
                shadow: (CGSize(width: 0, height: scale), 3 * scale, 0.2), in: cg
            )
            stroke(pill, UIColor(MediaWatchIndicatorStyle.countEdge), width: scale, in: cg)
            drawCentered(digits, attributes: attributes, in: rect)

        case .attached:
            let height = 52 * scale
            let width = max(48, 24 + CGFloat(String(count).count) * 16) * scale
            let radius = max(0, min(cornerRadius, min(width, height / 2)))
            let rect = topTrailingRect(width: width, height: height, inset: 0, canvasSize: canvasSize, isRTL: isRTL)
            if layer != .foreground {
                let platePath = CGMutablePath()
                let edgePath = CGMutablePath()
                if isRTL {
                    // Rounded bottom-trailing (bottom-right) corner.
                    let center = CGPoint(x: rect.maxX - radius, y: rect.maxY - radius)
                    platePath.move(to: CGPoint(x: rect.minX, y: rect.minY))
                    platePath.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                    platePath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
                    platePath.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi / 2, clockwise: false)
                    platePath.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    edgePath.move(to: CGPoint(x: rect.maxX, y: rect.minY))
                    edgePath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
                    edgePath.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi / 2, clockwise: false)
                    edgePath.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                } else {
                    // Rounded bottom-leading (bottom-left) corner.
                    let center = CGPoint(x: rect.minX + radius, y: rect.maxY - radius)
                    platePath.move(to: CGPoint(x: rect.minX, y: rect.minY))
                    platePath.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                    platePath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    platePath.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
                    platePath.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: .pi, clockwise: false)
                    edgePath.move(to: CGPoint(x: rect.minX, y: rect.minY))
                    edgePath.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
                    edgePath.addArc(center: center, radius: radius, startAngle: .pi, endAngle: .pi / 2, clockwise: true)
                    edgePath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                }
                platePath.closeSubpath()
                fill(platePath, UIColor(MediaWatchIndicatorStyle.countFill), shadow: (.zero, 8 * scale, 0.28), in: cg)
                stroke(edgePath, UIColor(MediaWatchIndicatorStyle.countEdge), width: scale, in: cg)
            }

            guard layer != .background else { return }
            let maxTextWidth = max(1, width - 24 * scale)
            let baseWidth = (digits as NSString).size(withAttributes: [.font: baseFont]).width
            let font = baseWidth > maxTextWidth
                ? UIFont.monospacedDigitSystemFont(
                    ofSize: max(baseFontSize * 0.5, baseFontSize * (maxTextWidth / baseWidth)), weight: fontWeight
                )
                : baseFont
            drawCentered(digits, attributes: [.font: font, .foregroundColor: foreground], in: rect)
        }
    }

    nonisolated private static func drawLibraryMark(
        _ mark: MediaLibraryMark,
        size badgeSize: CGFloat,
        inset: CGFloat,
        canvasSize: CGSize,
        isRTL: Bool,
        in cg: CGContext
    ) {
        let rect = topTrailingRect(
            width: badgeSize, height: badgeSize, inset: inset, canvasSize: canvasSize, isRTL: isRTL
        )
        // Matches `MediaLibraryMarkView`: grey 50% at 70% opacity.
        let secondaryColor = UIColor(white: 0.5, alpha: 0.7)
        let fontConfig = UIImage.SymbolConfiguration(pointSize: badgeSize, weight: .semibold)
        if mark == .requested {
            // A translucent face with the clock's hands, not its outer ring.
            fill(CGPath(ellipseIn: rect, transform: nil), secondaryColor, in: cg)
            guard let hands = UIImage(systemName: mark.systemImage, withConfiguration: fontConfig)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return }
            cg.saveGState()
            cg.addEllipse(in: rect.insetBy(dx: rect.width * 0.14, dy: rect.height * 0.14))
            cg.clip()
            drawTightAspectFit(hands, in: rect)
            cg.restoreGState()
            return
        }
        let paletteConfig = fontConfig.applying(
            UIImage.SymbolConfiguration(paletteColors: [.white, secondaryColor])
        )
        if let symbol = UIImage(systemName: mark.systemImage, withConfiguration: paletteConfig) {
            drawTightAspectFit(symbol, in: rect)
        }
    }

    nonisolated private static func drawDownloadBadge(
        state: MediaDownloadBadgeState,
        in rect: CGRect,
        cg: CGContext
    ) {
        cg.saveGState()
        cg.setShadow(
            offset: CGSize(width: 0, height: 1),
            blur: 4,
            color: UIColor.black.withAlphaComponent(0.45).cgColor
        )
        switch state {
        case .completed:
            drawSymbol(MediaDownloadBadge.completedSystemImage, tint: UIColor.white.withAlphaComponent(0.85), in: rect)
        case .failed:
            drawSymbol("exclamationmark.circle.fill", tint: .systemOrange, in: rect)
        case .inProgress(let fraction):
            drawDownloadRing(fraction: fraction ?? 0.25, dimmed: false, in: rect, cg: cg)
        case .paused(let fraction?):
            drawDownloadRing(fraction: fraction, dimmed: true, in: rect, cg: cg)
        case .paused(nil):
            drawSymbol("pause.circle.fill", tint: UIColor.white.withAlphaComponent(0.6), in: rect)
        }
        cg.restoreGState()
    }

    nonisolated private static func drawSymbol(_ name: String, tint: UIColor, in rect: CGRect) {
        let config = UIImage.SymbolConfiguration(pointSize: rect.width, weight: .regular)
        guard let symbol = UIImage(systemName: name, withConfiguration: config)?
            .withTintColor(tint, renderingMode: .alwaysOriginal) else { return }
        drawAspectFit(symbol, in: rect)
    }

    nonisolated private static func drawDownloadRing(
        fraction: Double,
        dimmed: Bool,
        in rect: CGRect,
        cg: CGContext
    ) {
        let diameter = rect.width * 0.86
        let lineWidth = max(rect.width * 0.18, 2)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = max(0.5, (diameter - lineWidth) / 2)

        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.28).cgColor)
        cg.setLineWidth(lineWidth)
        cg.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        cg.strokePath()

        let clamped = max(0.02, min(1.0, fraction))
        let startAngle = -CGFloat.pi / 2
        let endAngle = startAngle + CGFloat.pi * 2 * CGFloat(clamped)
        cg.setStrokeColor(UIColor.white.withAlphaComponent(dimmed ? 0.5 : 1.0).cgColor)
        cg.setLineWidth(lineWidth)
        cg.setLineCap(.round)
        cg.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        cg.strokePath()
    }

    /// Draws an SF Symbol trimmed to its visible alpha bounds and aspect-fit into
    /// `rect`, matching SwiftUI's `Image(systemName:).resizable().scaledToFit()`.
    nonisolated private static func drawTightAspectFit(_ image: UIImage, in rect: CGRect) {
        drawAspectFit(alphaTrimmed(image) ?? image, in: rect)
    }

    nonisolated private static func alphaTrimmed(_ image: UIImage) -> UIImage? {
        let rasterScale = max(image.scale, 2)
        guard Int(ceil(image.size.width * rasterScale)) > 0,
              Int(ceil(image.size.height * rasterScale)) > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = rasterScale
        format.opaque = false
        let materialized = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let cgImage = materialized.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bounds: CGRect? = pixels.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress,
                  let ctx = CGContext(
                      data: baseAddress, width: width, height: height,
                      bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                let row = y * width * 4
                for x in 0..<width where rawBuffer[row + x * 4 + 3] > 8 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            guard maxX >= minX, maxY >= minY else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
        guard let bounds, let cropped = cgImage.cropping(to: bounds) else { return nil }
        return UIImage(cgImage: cropped, scale: rasterScale, orientation: .up)
    }

    nonisolated private static func drawAspectFit(_ image: UIImage, in rect: CGRect) {
        let insets = image.alignmentRectInsets
        let contentWidth = max(0, image.size.width - insets.left - insets.right)
        let contentHeight = max(0, image.size.height - insets.top - insets.bottom)
        let effectiveWidth = contentWidth > 0 ? contentWidth : image.size.width
        let effectiveHeight = contentHeight > 0 ? contentHeight : image.size.height
        guard effectiveWidth > 0, effectiveHeight > 0 else { return }
        let ratio = min(rect.width / effectiveWidth, rect.height / effectiveHeight)
        image.draw(in: CGRect(
            x: rect.midX - effectiveWidth * ratio / 2 - (contentWidth > 0 ? insets.left * ratio : 0),
            y: rect.midY - effectiveHeight * ratio / 2 - (contentHeight > 0 ? insets.top * ratio : 0),
            width: image.size.width * ratio,
            height: image.size.height * ratio
        ))
    }

    static func image(
        source: UIImage?, overlay: UIImage? = nil, size: CGSize, scale: CGFloat,
        backgroundColor: UIColor? = nil, clipsToArtwork: Bool = true,
        artworkBackground: NativePosterArtworkBackground = .init(), aspectFit: Bool = false,
        drawOverlay: (CGContext) -> Void = { _ in }
    ) -> UIImage? {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0,
              source.map({ $0.size.width > 0 && $0.size.height > 0 }) ?? true else {
            PlozzLog.app.error("Unable to prepare native poster artwork with invalid dimensions")
            return nil
        }
        let gradient = gradient(for: artworkBackground)
        guard artworkBackground.scrim == nil || gradient != nil else { return nil }
        return compose(
            source: source, overlay: overlay, size: size, scale: scale, backgroundColor: backgroundColor,
            clipsToArtwork: clipsToArtwork, dimming: artworkBackground.dimming, gradient: gradient,
            aspectFit: aspectFit,
            drawOverlay: drawOverlay
        )
    }

    static func composite(
        source: UIImage?, overlay: UIImage?, size: CGSize, scale: CGFloat,
        backgroundColor: UIColor?, clipsToArtwork: Bool,
        artworkBackground: NativePosterArtworkBackground, extended: Bool = false
    ) async -> UIImage? {
        guard size.width.isFinite, size.height.isFinite, scale.isFinite,
              size.width > 0, size.height > 0, scale > 0,
              source.map({ $0.size.width > 0 && $0.size.height > 0 }) ?? true else {
            PlozzLog.app.error("Unable to prepare native poster artwork with invalid dimensions")
            return nil
        }
        let gradient = gradient(for: artworkBackground)
        guard artworkBackground.scrim == nil || gradient != nil else { return nil }
        return await composeOffMain(
            source: source, overlay: overlay, size: size, scale: scale,
            backgroundColor: backgroundColor, clipsToArtwork: clipsToArtwork,
            dimming: artworkBackground.dimming, gradient: gradient, extended: extended
        )
    }

    private static func gradient(for background: NativePosterArtworkBackground) -> CGGradient? {
        guard let scrim = background.scrim else { return nil }
        let stops = scrim.stops
        let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: stops.map { UIColor($0.color).cgColor } as CFArray,
            locations: stops.map(\.location)
        )
        if gradient == nil {
            PlozzLog.app.error("Unable to prepare native artwork legibility gradient")
        }
        return gradient
    }

    // Share one bounded lane with library cards rather than occupying Swift's
    // cooperative executor or starting an unbounded task per visible poster.
    nonisolated private static let composeQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Plozz native poster composition"
        queue.maxConcurrentOperationCount = ArtworkImageCache.artworkWorkersPerLane
        queue.qualityOfService = .userInitiated
        return queue
    }()

    static func composeOffMain(
        source: UIImage?, overlay: UIImage?, size: CGSize, scale: CGFloat,
        backgroundColor: UIColor?, clipsToArtwork: Bool, dimming: CGFloat = 0, gradient: CGGradient? = nil,
        aspectFit: Bool = false, extended: Bool = false, roundFittedCover: Bool = false
    ) async -> UIImage? {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                composeQueue.addOperation {
                    guard !cancelled.withLock({ $0 }) else { return continuation.resume(returning: nil) }
                    let image = autoreleasepool {
                        compose(
                            source: source, overlay: overlay, size: size, scale: scale,
                            backgroundColor: backgroundColor, clipsToArtwork: clipsToArtwork,
                            dimming: dimming, gradient: gradient, aspectFit: aspectFit, extended: extended,
                            roundFittedCover: roundFittedCover
                        )
                    }
                    continuation.resume(returning: cancelled.withLock { $0 } ? nil : image)
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Draws the pixels. Safe off the main actor; callers validate the dimensions.
    nonisolated static func compose(
        source: UIImage?, overlay: UIImage?, size: CGSize, scale: CGFloat,
        backgroundColor: UIColor?, clipsToArtwork: Bool, dimming: CGFloat = 0, gradient: CGGradient? = nil,
        aspectFit: Bool = false, extended: Bool = false, roundFittedCover: Bool = false,
        drawOverlay: (CGContext) -> Void = { _ in }
    ) -> UIImage {
        #if DEBUG
        compositionCounter.withLock {
            $0.total += 1
            if Thread.isMainThread { $0.main += 1 }
        }
        #endif
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.preferredRange = .standard
        format.opaque = !clipsToArtwork && backgroundColor?.cgColor.alpha == 1
        let bounds = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            if !clipsToArtwork {
                // UIKit allocates whole pixels even for fractional point sizes.
                // Map the complete drawing into that raster so its last row and
                // column cannot blend with the background before native focus.
                context.cgContext.scaleBy(
                    x: ceil(size.width * scale) / (size.width * scale),
                    y: ceil(size.height * scale) / (size.height * scale)
                )
            }
            if let background = backgroundColor ?? (source == nil ? .darkGray : nil) {
                background.setFill()
                context.fill(bounds)
            }
            if let source, extended {
                drawLandscape(source, in: context.cgContext, size: size)
            } else if let source {
                let ratio = aspectFit
                    ? min(size.width / source.size.width, size.height / source.size.height)
                    : max(size.width / source.size.width, size.height / source.size.height)
                let target = CGSize(width: source.size.width * ratio, height: source.size.height * ratio)
                let rect = CGRect(
                    x: (size.width - target.width) / 2, y: (size.height - target.height) / 2,
                    width: target.width, height: target.height
                )
                if roundFittedCover {
                    context.cgContext.saveGState()
                    UIBezierPath(roundedRect: rect, cornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius).addClip()
                }
                source.draw(in: rect)
                if roundFittedCover { context.cgContext.restoreGState() }
            }
            if dimming > 0 {
                context.cgContext.setFillColor(UIColor.black.withAlphaComponent(dimming).cgColor)
                context.cgContext.fill(bounds)
            }
            if let gradient {
                context.cgContext.drawLinearGradient(
                    gradient, start: CGPoint(x: bounds.midX, y: bounds.minY),
                    end: CGPoint(x: bounds.midX, y: bounds.maxY), options: []
                )
            }
            overlay?.draw(in: bounds)
            context.cgContext.saveGState()
            context.cgContext.translateBy(x: 0, y: size.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            drawOverlay(context.cgContext)
            context.cgContext.restoreGState()
            if clipsToArtwork {
                // Round the composed pixels once. Clipping each draw separately
                // exposes the artwork through the badge's antialiased edge.
                // Cover the full raster, including the extra pixel allocated for
                // fractional point sizes. An antialiased outer eraser edge leaves
                // a residual row/column that UIKit also treats as highlight alpha.
                let outside = UIBezierPath(rect: bounds.insetBy(dx: -1, dy: -1))
                outside.append(UIBezierPath(
                    roundedRect: bounds,
                    cornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius
                ))
                outside.usesEvenOddFillRule = true
                context.cgContext.setBlendMode(.destinationOut)
                UIColor.black.setFill()
                outside.fill()
            }
        }
    }

    // The landscape fill has no blur. Draw its mirror in the same pass as the
    // chrome so a late Continue Watching row doesn't rasterize on the main actor.
    nonisolated private static func drawLandscape(_ image: UIImage, in context: CGContext, size: CGSize) {
        let geometry = ExtendedArtworkGeometry(
            slot: size, artworkAspectRatio: ContinueWatchingCardShape.artworkAspectRatio,
            sideCrop: ContinueWatchingCardShape.artworkSideCrop
        )
        let ratio = max(geometry.renderedWidth / image.size.width, geometry.pictureHeight / image.size.height)
        let width = image.size.width * ratio, height = image.size.height * ratio
        let rect = CGRect(x: (size.width - width) / 2, y: (geometry.pictureHeight - height) / 2,
                          width: width, height: height)
        image.draw(in: rect)
        guard geometry.reflectionHeight > 0 else { return }
        let seam = geometry.pictureHeight - ExtendedArtworkWash.seamOverlap
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: seam, width: size.width, height: size.height - seam))
        context.translateBy(x: 0, y: seam + geometry.pictureHeight)
        context.scaleBy(x: 1, y: -1)
        image.draw(in: rect)
        context.restoreGState()
        let stops = ExtendedArtworkWash.gradient.stops
        guard let wash = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                    colors: stops.map { UIColor($0.color).cgColor } as CFArray,
                                    locations: stops.map(\.location)) else {
            PlozzLog.app.error("Unable to prepare landscape reflection gradient")
            return
        }
        context.drawLinearGradient(wash, start: CGPoint(x: 0, y: seam),
                                   end: CGPoint(x: 0, y: size.height), options: [])
    }
}

@MainActor
enum NativePosterBitmapCache {
    private final class Entry {
        weak var source: UIImage?
        let image: UIImage
        let cost: Int
        var access: UInt64

        init(source: UIImage?, image: UIImage, cost: Int, access: UInt64) {
            self.source = source
            self.image = image
            self.cost = cost
            self.access = access
        }
    }

    static let byteLimit = ArtworkMemoryBudget.current.compositeBytes
    static let countLimit = ArtworkMemoryBudget.current.compositeCount
    private(set) static var retainedBytes = 0
    private(set) static var renderCount = 0
    private(set) static var purges = 0
    private static var cache: [NSObject: Entry] = [:]
    private static var clock: UInt64 = 0
    private static let memoryWarning = NotificationCenter.default.addObserver(
        forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
    ) { _ in
        MainActor.assumeIsolated {
            cache.removeAll()
            retainedBytes = 0
            purges &+= 1
        }
    }

    static func cachedImage(source: UIImage?, key: NSObject) -> UIImage? {
        clock &+= 1
        guard let entry = cache[key], entry.source === source else { return nil }
        entry.access = clock
        return entry.image
    }

    static func observePurges() -> Int {
        _ = memoryWarning
        return purges
    }

    static func store(_ image: UIImage, source: UIImage?, key: NSObject) {
        renderCount += 1
        if let replaced = cache.removeValue(forKey: key) { retainedBytes -= replaced.cost }
        guard let pixels = image.cgImage else { return }
        let (cost, overflow) = pixels.bytesPerRow.multipliedReportingOverflow(by: pixels.height)
        guard !overflow, cost <= byteLimit else { return }
        _ = memoryWarning
        while !cache.isEmpty && (retainedBytes + cost > byteLimit || cache.count >= countLimit) {
            guard let oldest = cache.min(by: { $0.value.access < $1.value.access }) else { break }
            retainedBytes -= oldest.value.cost
            cache.removeValue(forKey: oldest.key)
        }
        clock &+= 1
        cache[key] = Entry(source: source, image: image, cost: cost, access: clock)
        retainedBytes += cost
    }
}

/// Browse uses the same native artwork shape and aligned indicator foreground as poster rows.
@MainActor
enum NativeLibraryPosterBitmap {
    struct Presentation: Equatable {
        let preservesArtwork: Bool
        let playback: MediaPlaybackIndicatorState?
        let symbol: MediaArtworkPlaceholder.Symbol
        let title: String? // l10n:content — resolved provider title or spoiler-safe caption
        let hidesStatus: Bool
        let metrics: PlozzMetrics
        let palette: ThemePalette
        let watchIndicator: WatchStatusIndicator
        let watchIndicatorColor: WatchIndicatorColor
        let episodeCountStyle: EpisodeCountBadgeStyle
        let showsEpisodeCount: Bool
        let showsProgressBars: Bool
        let seerConnected: Bool
        let locale: Locale
        let layoutDirection: LayoutDirection
        let colorScheme: ColorScheme
        let contrast: ColorSchemeContrast
        let dynamicTypeSize: DynamicTypeSize
        let legibilityWeight: LegibilityWeight?

        var indicators: MediaCardPlaybackIndicators? {
            playback.map {
                MediaCardPlaybackIndicators(
                    playback: $0, hidesStatus: hidesStatus,
                    showsProgressBar: showsProgressBars, badgeInset: 8,
                    progressHeight: metrics.progressBarHeight,
                    progressHorizontalInset: 16, progressBottomInset: 16,
                    artworkCornerRadius: PlozzTheme.Metrics.nativePosterArtworkCornerRadius
                )
            }
        }

        init(item: MediaItem?, spoilerSettings: SpoilerSettings, environment: EnvironmentValues) {
            preservesArtwork = item.map(PosterCardPresentation.fitsArtwork(for:)) ?? false
            playback = item.map(MediaPlaybackIndicatorState.init)
            symbol = item.map { .init(for: $0) } ?? .playback
            title = environment.plozzCardCaptionsHidden ? item.map {
                $0.posterCaptionTitle(spoilerSettings: spoilerSettings).resolve(locale: environment.locale)
            } : nil
            hidesStatus = item.map(spoilerSettings.shouldHideThumbnail(for:)) ?? false
            metrics = environment.plozzMetrics
            palette = environment.themePalette
            watchIndicator = environment.plozzWatchStatusIndicator
            watchIndicatorColor = environment.plozzWatchIndicatorColor
            episodeCountStyle = environment.plozzEpisodeCountBadgeStyle
            showsEpisodeCount = environment.plozzShowsUnwatchedEpisodeCount
            showsProgressBars = environment.plozzShowsProgressBars
            seerConnected = environment.plozzSeerConnected
            locale = environment.locale
            layoutDirection = environment.layoutDirection
            colorScheme = environment.colorScheme
            contrast = environment.colorSchemeContrast
            dynamicTypeSize = environment.dynamicTypeSize
            legibilityWeight = environment.legibilityWeight
        }
    }

    final class Key: NSObject {
        let source: ObjectIdentifier?
        let presentation: Presentation
        let size: CGSize
        let scale: CGFloat

        init(image: UIImage?, presentation: Presentation, size: CGSize, scale: CGFloat) {
            source = image.map(ObjectIdentifier.init)
            self.presentation = presentation
            self.size = size
            self.scale = scale
        }

        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(source)
            hasher.combine(size.width)
            hasher.combine(size.height)
            hasher.combine(scale)
            return hasher.finalize()
        }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? Key else { return false }
            return source == other.source && size == other.size && scale == other.scale
                && presentation == other.presentation
        }
    }

    static var byteLimit: Int { NativePosterBitmapCache.byteLimit }
    static var countLimit: Int { NativePosterBitmapCache.countLimit }
    static var retainedBytes: Int { NativePosterBitmapCache.retainedBytes }
    static var renderCount: Int { NativePosterBitmapCache.renderCount }

    private struct Content: View {
        let presentation: Presentation
        let hasArtwork: Bool
        let size: CGSize
        let environment: EnvironmentValues

        var body: some View {
            NativeLibraryArtworkOverlay(
                symbol: presentation.symbol, hasArtwork: hasArtwork,
                isFolder: presentation.playback?.kind == .folder,
                isFocused: false,
                indicators: presentation.indicators,
                title: presentation.title.map { Text(verbatim: $0) }
            )
            .frame(width: size.width, height: size.height)
            .environment(\.nativePosterIndicatorLayer, .background)
            .environment(\.self, environment)
            .plozzChromeFocused(false)
        }
    }

    static func overlay(key: Key, environment: EnvironmentValues) -> NativePosterOverlay? {
        guard let indicators = key.presentation.indicators else { return nil }
        let indicatorKey = NativePosterArtworkBitmap.IndicatorKey(
            .media(indicators), environment: environment, layer: .foreground
        )
        guard let placement = indicatorKey.overlayPlacement,
              let image = NativePosterArtworkBitmap.indicatorImage(
                  key: indicatorKey, size: key.size, scale: key.scale, environment: environment
              ) else { return nil }
        return NativePosterOverlay(image: image, placement: placement, layoutDirection: indicatorKey.layoutDirection)
    }

    /// The composite for `key`, if it is still cached for this exact source image.
    static func cachedImage(source: UIImage?, key: Key) -> UIImage? {
        NativePosterBitmapCache.cachedImage(source: source, key: key)
    }

    static func image(source: UIImage?, key: Key, environment: EnvironmentValues) -> UIImage? {
        if let cached = cachedImage(source: source, key: key) { return cached }
        guard let overlay = indicatorLayer(source: source, key: key, environment: environment) else { return nil }
        let image = NativePosterArtworkBitmap.compose(
            source: source, overlay: overlay, size: key.size, scale: key.scale,
            backgroundColor: key.presentation.symbol == .folder ? nil : .darkGray,
            clipsToArtwork: LegacyTVFocusShape.needsExplicitCorners,
            aspectFit: key.presentation.preservesArtwork, roundFittedCover: key.presentation.symbol == .folder
        )
        NativePosterBitmapCache.store(image, source: source, key: key)
        return image
    }

    /// Renders the SwiftUI indicator layer here, which needs the main actor, and draws the
    /// full-size poster on a background thread. Concurrent misses for one key may both draw;
    /// a cancelled caller stores nothing.
    static func composite(source: UIImage?, key: Key, environment: EnvironmentValues) async -> UIImage? {
        if let cached = cachedImage(source: source, key: key) { return cached }
        // A cell that scrolled away cancels before its indicator layer is rendered.
        guard !Task.isCancelled,
              let overlay = indicatorLayer(source: source, key: key, environment: environment) else { return nil }
        let purgesBefore = NativePosterBitmapCache.observePurges()
        // Awaited directly rather than detached, so a cell that scrolls away cancels the draw too.
        guard let image = await NativePosterArtworkBitmap.composeOffMain(
            source: source, overlay: overlay, size: key.size, scale: key.scale,
            backgroundColor: key.presentation.symbol == .folder ? nil : .darkGray,
            clipsToArtwork: LegacyTVFocusShape.needsExplicitCorners,
            aspectFit: key.presentation.preservesArtwork, roundFittedCover: key.presentation.symbol == .folder
        ),
              !Task.isCancelled else { return nil }
        if NativePosterBitmapCache.purges == purgesBefore {
            NativePosterBitmapCache.store(image, source: source, key: key)
        }
        return image
    }

    private static func indicatorLayer(source: UIImage?, key: Key, environment: EnvironmentValues) -> UIImage? {
        let size = key.size
        guard size.width.isFinite, size.height.isFinite, key.scale.isFinite,
              size.width > 0, size.height > 0, key.scale > 0,
              source.map({ $0.size.width > 0 && $0.size.height > 0 }) ?? true else {
            PlozzLog.app.error("Unable to composite library artwork with invalid dimensions")
            return nil
        }
        // The full inherited environment can own library providers. Keep it out
        // of the shared cache and release the view graph after producing pixels.
        let active = ImageRenderer(content: Content(
            presentation: key.presentation, hasArtwork: source != nil, size: size, environment: environment
        ))
        active.scale = key.scale
        // Materialize on the main actor before background composition. A deferred
        // SwiftUI image can reuse placeholder pixels when the new overlay is empty.
        var overlay: UIImage?
        active.render(rasterizationScale: key.scale) { _, draw in
            overlay = NativePosterArtworkBitmap.image(
                source: nil, size: size, scale: key.scale, backgroundColor: .clear,
                clipsToArtwork: false, drawOverlay: draw
            )
        }
        guard let overlay, overlay.cgImage != nil else {
            PlozzLog.app.error("Unable to render composited library indicators")
            return nil
        }
        return overlay
    }

}
#endif
