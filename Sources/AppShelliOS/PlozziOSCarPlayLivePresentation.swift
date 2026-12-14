#if os(iOS)
import AVFoundation
import CarPlay
import CoreModels
import CoreUI
import FeatureLiveTVCore
import MediaPlayer
import UIKit

enum CarPlayLiveBandwidthPolicy {
    static let audioOnlyPeakBitRate: Double = 384_000
    static let audioOnlyMaximumResolution = CGSize(width: 1, height: 1)

    static func prefersAudioOnlyHLS(
        supportsVideoPlayback: Bool,
        isMotionRestricted: Bool,
        isExternalPlaybackActive: Bool
    ) -> Bool {
        guard supportsVideoPlayback else { return true }
        return isMotionRestricted && !isExternalPlaybackActive
    }

    static func apply(to item: AVPlayerItem, prefersAudioOnly: Bool) {
        let targetBitRate = prefersAudioOnly ? audioOnlyPeakBitRate : 0
        let targetResolution = prefersAudioOnly ? audioOnlyMaximumResolution : .zero
        if item.preferredPeakBitRate != targetBitRate {
            item.preferredPeakBitRate = targetBitRate
        }
        if item.preferredMaximumResolution != targetResolution {
            item.preferredMaximumResolution = targetResolution
        }
    }
}

enum CarPlayLiveTimeFormatting {
    static func shortTime(_ date: Date, locale: Locale, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func timeRange(start: Date, end: Date, locale: Locale, timeZone: TimeZone = .current) -> String {
        "\(shortTime(start, locale: locale, timeZone: timeZone)) – \(shortTime(end, locale: locale, timeZone: timeZone))"
    }
}

struct CarPlayLiveCategory: Equatable {
    enum Kind: Equatable {
        case favorites
        case allChannels
        case category(String)
    }

    let kind: Kind
    let title: String
    let symbolName: String
    let channels: [LiveTVPrototypeChannel]

    static func build(
        from channels: [LiveTVPrototypeChannel],
        favoriteIDs: Set<String>,
        orderedCategories: [String],
        favoritesTitle: String,
        allChannelsTitle: String
    ) -> [CarPlayLiveCategory] {
        guard !channels.isEmpty else { return [] }
        var result: [CarPlayLiveCategory] = []

        let favorites = channels.filter { favoriteIDs.contains($0.id) }
        if !favorites.isEmpty {
            result.append(.init(kind: .favorites, title: favoritesTitle, symbolName: "star.fill", channels: favorites))
        }

        result.append(.init(kind: .allChannels, title: allChannelsTitle, symbolName: "tv", channels: channels))

        var categoryNames = orderedCategories
        if categoryNames.isEmpty {
            var seen = Set<String>()
            for channel in channels {
                for raw in channel.categories {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let key = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    if seen.insert(key).inserted {
                        categoryNames.append(trimmed)
                    }
                }
            }
        }

        for name in categoryNames {
            let key = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let matching = channels.filter { channel in
                channel.categories.contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) == key
                }
            }
            if !matching.isEmpty {
                result.append(.init(kind: .category(name), title: name, symbolName: "rectangle.stack", channels: matching))
            }
        }
        return result
    }
}

struct CarPlayLiveRowPresentation: Equatable {
    let text: String
    let detailText: String?
    let elapsed: TimeInterval
    let duration: TimeInterval
    let progress: CGFloat

    init(
        channel: LiveTVPrototypeChannel,
        current: LiveTVPrototypeProgram?,
        next: LiveTVPrototypeProgram?,
        now: Date,
        locale: Locale,
        timeZone: TimeZone = .current,
        nowLabel: String,
        nextLabel: String
    ) {
        if let current {
            text = "\(nowLabel): \(current.title)" // l10n:content - resolved CarPlay label with provider programme title.
            if let next {
                let nextStart = CarPlayLiveTimeFormatting.shortTime(next.start, locale: locale, timeZone: timeZone)
                detailText = "\(nextLabel): \(next.title) (\(nextStart))" // l10n:content - resolved CarPlay label with programme title and formatted start time.
            } else {
                let range = CarPlayLiveTimeFormatting.timeRange(start: current.start, end: current.end, locale: locale, timeZone: timeZone)
                detailText = "\(channel.name) · \(range)" // l10n:content - provider channel name and formatted programme range.
            }
            let rawDuration = current.end.timeIntervalSince(current.start)
            if rawDuration.isFinite, rawDuration > 0 {
                duration = rawDuration
                elapsed = min(max(now.timeIntervalSince(current.start), 0), rawDuration)
                progress = CGFloat(current.progress(at: now))
            } else {
                duration = 0
                elapsed = 0
                progress = 0
            }
        } else if let next {
            text = channel.name
            let nextStart = CarPlayLiveTimeFormatting.shortTime(next.start, locale: locale, timeZone: timeZone)
            detailText = "\(nextLabel): \(next.title) (\(nextStart))" // l10n:content - resolved CarPlay label with programme title and formatted start time.
            elapsed = 0
            duration = 0
            progress = 0
        } else {
            text = channel.name
            detailText = channel.category.isEmpty ? nil : channel.category
            elapsed = 0
            duration = 0
            progress = 0
        }
    }
}

enum CarPlayLiveNowPlayingPresentation {
    static func info(
        channel: LiveTVPrototypeChannel,
        program: LiveTVPrototypeProgram?,
        now: Date,
        behindLiveSeconds: TimeInterval,
        isPaused: Bool,
        prefersAudioOnly: Bool = false,
        artwork: MPMediaItemArtwork?,
        locale: Locale,
        timeZone: TimeZone = .current
    ) -> [String: Any] {
        let mediaType: MPNowPlayingInfoMediaType = prefersAudioOnly ? .audio : .video
        var result: [String: Any] = [
            MPNowPlayingInfoPropertyMediaType: mediaType.rawValue
        ]
        if let artwork {
            result[MPMediaItemPropertyArtwork] = artwork
        }
        guard let program else {
            result[MPMediaItemPropertyTitle] = channel.name
            if !channel.category.isEmpty {
                result[MPMediaItemPropertyArtist] = channel.category
            }
            result[MPNowPlayingInfoPropertyIsLiveStream] = true
            return result
        }

        result[MPMediaItemPropertyTitle] = program.title
        result[MPMediaItemPropertyArtist] = channel.name
        let timeRange = CarPlayLiveTimeFormatting.timeRange(
            start: program.start, end: program.end, locale: locale, timeZone: timeZone
        )
        if let subtitle = resolvedSubtitle(for: program) {
            result[MPMediaItemPropertyAlbumTitle] = "\(subtitle) · \(timeRange)" // l10n:content - provider programme subtitle and formatted time range.
        } else {
            result[MPMediaItemPropertyAlbumTitle] = timeRange
        }

        let duration = program.end.timeIntervalSince(program.start)
        if duration.isFinite, duration > 0 {
            let offset = behindLiveSeconds.isFinite ? max(0, behindLiveSeconds) : 0
            let effectiveNow = now.addingTimeInterval(-offset)
            let elapsed = min(max(effectiveNow.timeIntervalSince(program.start), 0), duration)
            result[MPNowPlayingInfoPropertyIsLiveStream] = false
            result[MPMediaItemPropertyPlaybackDuration] = duration
            result[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
            result[MPNowPlayingInfoPropertyPlaybackRate] = isPaused ? 0.0 : 1.0
            result[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        } else {
            result[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        return result
    }

    private static func resolvedSubtitle(for program: LiveTVPrototypeProgram) -> String? {
        let candidates = [program.subtitle, program.details?.episode ?? ""]
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.caseInsensitiveCompare(program.title.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame {
                continue
            }
            return trimmed
        }
        return nil
    }
}

@MainActor
enum CarPlayLiveArtwork {
    private static let nowPlayingCanvasSide: CGFloat = 600

    static func categorySymbolImage(_ symbolName: String, scale: CGFloat) -> UIImage? {
        guard let base = UIImage(systemName: symbolName) else { return nil }
        let dark = base.withTintColor(.white, renderingMode: .alwaysOriginal)
        let light = base.withTintColor(.label, renderingMode: .alwaysOriginal)
        return combineAdaptive(dark: dark, light: light, scale: scale)
    }

    static func listLogoSize() -> CGSize {
        let max = CPListItem.maximumImageSize
        guard max.width > 0, max.height > 0 else { return CGSize(width: 44, height: 44) }
        return max
    }

    static func cachedListLogo(
        for channel: LiveTVPrototypeChannel,
        size: CGSize,
        scale: CGFloat,
        progress: CGFloat? = nil
    ) -> UIImage {
        if let logoURL = channel.logoURL,
           let dark = ChannelLogoUIKitLoader.cached(for: logoURL, prefersLight: false) {
            let light = ChannelLogoUIKitLoader.cached(for: logoURL, prefersLight: true) ?? dark
            return adaptiveLogoImage(dark: dark, light: light, channelName: channel.name, size: size, scale: scale, progress: progress)
        }
        return adaptiveBadgeImage(channelName: channel.name, size: size, scale: scale, progress: progress)
    }

    static func cachedNowPlayingLogo(for channel: LiveTVPrototypeChannel) -> MPMediaItemArtwork? {
        guard let logoURL = channel.logoURL,
              let resolved = ChannelLogoUIKitLoader.cached(for: logoURL, prefersLight: false) else { return nil }
        return nowPlayingLogoArtwork(resolved: resolved, channelName: channel.name)
    }

    static func loadNowPlayingArtwork(
        channel: LiveTVPrototypeChannel,
        program: LiveTVPrototypeProgram?,
        imageLoader: @MainActor (URL) async -> UIImage? = {
            await ArtworkImageCache.shared.image(for: $0, variant: .landscapeCard)
        },
        logoLoader: @MainActor (URL) async -> ChannelLogoResolvedArtwork? = {
            await ChannelLogoUIKitLoader.load(for: $0, prefersLight: false)
        }
    ) async -> MPMediaItemArtwork {
        if let guideURL = program?.details?.artworkURL,
           let image = await imageLoader(guideURL),
           !Task.isCancelled {
            return uncroppedArtwork(from: image)
        }
        if let logoURL = channel.logoURL,
           let resolved = await logoLoader(logoURL),
           !Task.isCancelled {
            return nowPlayingLogoArtwork(resolved: resolved, channelName: channel.name)
        }
        return nowPlayingBadgeArtwork(channelName: channel.name)
    }

    static func uncroppedArtwork(from image: UIImage) -> MPMediaItemArtwork {
        let bounds = CGSize(width: max(1, image.size.width), height: max(1, image.size.height))
        return MPMediaItemArtwork(boundsSize: bounds) { size in
            let target = CGSize(width: max(1, size.width), height: max(1, size.height))
            let format = UIGraphicsImageRendererFormat.preferred()
            format.scale = 1
            format.opaque = false
            return UIGraphicsImageRenderer(size: target, format: format).image { _ in
                let drawRect = AVMakeRect(aspectRatio: bounds, insideRect: CGRect(origin: .zero, size: target))
                image.draw(in: drawRect)
            }
        }
    }

    private static func nowPlayingLogoArtwork(
        resolved: ChannelLogoResolvedArtwork,
        channelName: String
    ) -> MPMediaItemArtwork {
        let bounds = CGSize(width: nowPlayingCanvasSide, height: nowPlayingCanvasSide)
        return MPMediaItemArtwork(boundsSize: bounds) { size in
            renderLogoPlate(
                resolved: resolved,
                channelName: channelName,
                size: CGSize(width: max(1, size.width), height: max(1, size.height)),
                scale: 1,
                cornerRadius: 0,
                drawsBorder: false
            )
        }
    }

    private static func nowPlayingBadgeArtwork(channelName: String) -> MPMediaItemArtwork {
        let bounds = CGSize(width: nowPlayingCanvasSide, height: nowPlayingCanvasSide)
        let plate = ChannelLogoUIKitLoader.defaultPlate(prefersLight: false)
        return MPMediaItemArtwork(boundsSize: bounds) { size in
            renderBadgePlate(
                channelName: channelName,
                plate: plate,
                size: CGSize(width: max(1, size.width), height: max(1, size.height)),
                scale: 1,
                cornerRadius: 0,
                drawsBorder: false
            )
        }
    }

    private static func adaptiveLogoImage(
        dark: ChannelLogoResolvedArtwork,
        light: ChannelLogoResolvedArtwork,
        channelName: String,
        size: CGSize,
        scale: CGFloat,
        progress: CGFloat? = nil
    ) -> UIImage {
        let radius = size.height * 0.18
        let darkImage = renderLogoPlate(
            resolved: dark, channelName: channelName, size: size, scale: scale,
            cornerRadius: radius, drawsBorder: true, progress: progress
        )
        let lightImage = renderLogoPlate(
            resolved: light, channelName: channelName, size: size, scale: scale,
            cornerRadius: radius, drawsBorder: true, progress: progress
        )
        return combineAdaptive(dark: darkImage, light: lightImage, scale: scale)
    }

    private static func adaptiveBadgeImage(
        channelName: String,
        size: CGSize,
        scale: CGFloat,
        progress: CGFloat? = nil
    ) -> UIImage {
        let radius = size.height * 0.18
        let darkImage = renderBadgePlate(
            channelName: channelName, plate: ChannelLogoUIKitLoader.defaultPlate(prefersLight: false),
            size: size, scale: scale, cornerRadius: radius, drawsBorder: true, progress: progress
        )
        let lightImage = renderBadgePlate(
            channelName: channelName, plate: ChannelLogoUIKitLoader.defaultPlate(prefersLight: true),
            size: size, scale: scale, cornerRadius: radius, drawsBorder: true, progress: progress
        )
        return combineAdaptive(dark: darkImage, light: lightImage, scale: scale)
    }

    private static func combineAdaptive(dark: UIImage, light: UIImage, scale: CGFloat) -> UIImage {
        let asset = UIImageAsset()
        asset.register(light, with: UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .light),
            UITraitCollection(displayScale: scale)
        ]))
        asset.register(dark, with: UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(displayScale: scale)
        ]))
        return asset.image(with: UITraitCollection(traitsFrom: [
            UITraitCollection(userInterfaceStyle: .dark),
            UITraitCollection(displayScale: scale)
        ]))
    }

    private nonisolated static func renderLogoPlate(
        resolved: ChannelLogoResolvedArtwork,
        channelName: String,
        size: CGSize,
        scale: CGFloat,
        cornerRadius: CGFloat,
        drawsBorder: Bool,
        progress: CGFloat? = nil
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = scale
        format.opaque = cornerRadius <= 0
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            let clip = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius)
            clip.addClip()
            resolved.plate.uiColor.setFill()
            context.fill(bounds)

            let inset = resolved.isTile ? size.height * 0.06 : size.height * 0.14
            let barReserve: CGFloat = progress != nil ? max(6, size.height * 0.14) : 0
            let contentRect = CGRect(
                x: inset,
                y: inset * 0.85,
                width: max(1, size.width - inset * 2),
                height: max(1, size.height - inset * 1.7 - barReserve)
            )
            if resolved.image.size.width > 0, resolved.image.size.height > 0 {
                let targetRect = AVMakeRect(aspectRatio: resolved.image.size, insideRect: contentRect)
                if resolved.rendersInkLight {
                    let tinted = resolved.image.withTintColor(
                        UIColor.white.withAlphaComponent(0.92), renderingMode: .alwaysOriginal
                    )
                    tinted.draw(in: targetRect)
                } else {
                    if resolved.isTile {
                        let tileRadius = max(2, targetRect.height * 0.08)
                        context.cgContext.saveGState()
                        UIBezierPath(roundedRect: targetRect, cornerRadius: tileRadius).addClip()
                        resolved.image.draw(in: targetRect)
                        context.cgContext.restoreGState()
                    } else {
                        resolved.image.draw(in: targetRect)
                    }
                }
            } else {
                drawChannelLabel(channelName, in: contentRect, isLightPlate: resolved.plate.isLight)
            }

            if let progress {
                drawProgressBar(progress, in: bounds, isLightPlate: resolved.plate.isLight)
            }

            if drawsBorder {
                let strokeColor = (resolved.plate.isLight ? UIColor.black : UIColor.white).withAlphaComponent(0.14)
                strokeColor.setStroke()
                let border = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: max(0, cornerRadius - 0.5))
                border.lineWidth = 1
                border.stroke()
            }
        }
    }

    private nonisolated static func renderBadgePlate(
        channelName: String,
        plate: ChannelLogoPlateColors,
        size: CGSize,
        scale: CGFloat,
        cornerRadius: CGFloat,
        drawsBorder: Bool,
        progress: CGFloat? = nil
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = scale
        format.opaque = cornerRadius <= 0
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            let clip = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius)
            clip.addClip()
            plate.uiColor.setFill()
            context.fill(bounds)

            let inset = size.height * 0.12
            let barReserve: CGFloat = progress != nil ? max(6, size.height * 0.14) : 0
            let contentRect = CGRect(
                x: inset,
                y: inset * 0.85,
                width: max(1, size.width - inset * 2),
                height: max(1, size.height - inset * 1.7 - barReserve)
            )
            drawChannelLabel(channelName, in: contentRect, isLightPlate: plate.isLight)

            if let progress {
                drawProgressBar(progress, in: bounds, isLightPlate: plate.isLight)
            }

            if drawsBorder {
                let strokeColor = (plate.isLight ? UIColor.black : UIColor.white).withAlphaComponent(0.14)
                strokeColor.setStroke()
                let border = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerRadius: max(0, cornerRadius - 0.5))
                border.lineWidth = 1
                border.stroke()
            }
        }
    }

    private nonisolated static func drawProgressBar(_ progress: CGFloat, in bounds: CGRect, isLightPlate: Bool) {
        let clamped = min(max(progress, 0), 1)
        let barHeight: CGFloat = max(2.5, bounds.height * 0.065)
        let horizontalInset: CGFloat = bounds.width * 0.12
        let bottomInset: CGFloat = bounds.height * 0.09
        let trackRect = CGRect(
            x: horizontalInset,
            y: bounds.height - bottomInset - barHeight,
            width: max(1, bounds.width - horizontalInset * 2),
            height: barHeight
        )
        let barColor = isLightPlate ? UIColor.black : UIColor.white
        barColor.withAlphaComponent(0.26).setFill()
        UIBezierPath(roundedRect: trackRect, cornerRadius: barHeight / 2).fill()

        let fillWidth = max(barHeight, trackRect.width * clamped)
        let fillRect = CGRect(x: trackRect.minX, y: trackRect.minY, width: min(trackRect.width, fillWidth), height: barHeight)
        barColor.withAlphaComponent(0.95).setFill()
        UIBezierPath(roundedRect: fillRect, cornerRadius: barHeight / 2).fill()
    }

    private nonisolated static func drawChannelLabel(_ name: String, in rect: CGRect, isLightPlate: Bool) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let fontSize = max(9, rect.height * 0.24)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: isLightPlate ? UIColor.black : UIColor.white,
            .paragraphStyle: paragraph
        ]
        let attributed = NSAttributedString(string: trimmed, attributes: attributes)
        let measured = attributed.boundingRect(
            with: CGSize(width: rect.width, height: rect.height),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        let drawHeight = min(rect.height, ceil(measured.height))
        let drawRect = CGRect(
            x: rect.minX,
            y: rect.minY + (rect.height - drawHeight) / 2,
            width: rect.width,
            height: drawHeight
        )
        attributed.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
    }
}
#endif
