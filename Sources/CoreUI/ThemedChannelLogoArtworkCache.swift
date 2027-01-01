#if canImport(UIKit)
import Foundation
import UIKit

public struct ThemedChannelLogoIdentity: Hashable, Sendable {
    public let url: URL
    public let providerRequestsDarkBackground: Bool

    public init(url: URL, providerRequestsDarkBackground: Bool) {
        self.url = url
        self.providerRequestsDarkBackground = providerRequestsDarkBackground
    }
}

public final class ThemedChannelLogoArtworkCache: @unchecked Sendable {
    public static let shared = ThemedChannelLogoArtworkCache(capacity: 4_000)

    struct Pair {
        let dark: ChannelLogoExtraction.Prepared
        let light: ChannelLogoExtraction.Prepared

        func prepared(theme: ChannelLogoExtraction.Theme) -> ChannelLogoExtraction.Prepared {
            theme == .dark ? dark : light
        }
    }

    public enum WriteOutcome: Equatable, Sendable {
        case built
        case restoredFromStore
        case unavailable
    }

    public let capacity: Int
    private let lock = NSLock()
    private var pairs: [ThemedChannelLogoIdentity: Pair] = [:]
    private var insertionOrder: [ThemedChannelLogoIdentity] = []
    private var required = Set<ThemedChannelLogoIdentity>()
    private var nextSweepAt = 0
    private var probes = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func prepared(for identity: ThemedChannelLogoIdentity, theme: ChannelLogoExtraction.Theme) -> ChannelLogoExtraction.Prepared? {
        lock.withLock { pairs[identity]?.prepared(theme: theme) }
    }

    public func contains(_ identity: ThemedChannelLogoIdentity) -> Bool {
        lock.withLock { pairs[identity] != nil }
    }

    public var count: Int { lock.withLock { pairs.count } }

    public var preparedStoreProbeCount: Int { lock.withLock { probes } }

    public func removeAll() {
        lock.withLock {
            pairs.removeAll()
            insertionOrder.removeAll()
            nextSweepAt = 0
        }
    }

    public struct RequiredLogo: Sendable {
        public let identity: ThemedChannelLogoIdentity
        public let variants: [URL]?

        public init(identity: ThemedChannelLogoIdentity, variants: [URL]?) {
            self.identity = identity
            self.variants = variants
        }
    }

    public func require(_ logos: [RequiredLogo]) {
        var keys = Set<String>()
        for logo in logos {
            for theme in [ChannelLogoExtraction.Theme.dark, .light] {
                keys.insert(PreparedChannelLogoStore.key(
                    url: logo.identity.url, variants: logo.variants,
                    providerRequestsDarkBackground: logo.identity.providerRequestsDarkBackground, theme: theme,
                    guideSized: true))
            }
        }
        PreparedChannelLogoStore.protect(keys: keys)
        lock.withLock { required.formUnion(logos.map(\.identity)) }
    }

    @discardableResult
    public func store(identity: ThemedChannelLogoIdentity, knownUnprepared: Bool = false, logoData: () -> Data?) -> WriteOutcome {
        let flag = identity.providerRequestsDarkBackground
        let darkKey = PreparedChannelLogoStore.key(url: identity.url, variants: nil, providerRequestsDarkBackground: flag, theme: .dark, guideSized: true)
        let lightKey = PreparedChannelLogoStore.key(url: identity.url, variants: nil, providerRequestsDarkBackground: flag, theme: .light, guideSized: true)
        if !knownUnprepared, let pair = restored(darkKey: darkKey, lightKey: lightKey) {
            insert(pair, for: identity)
            return .restoredFromStore
        }
        guard let data = logoData(), let analysis = ChannelLogoExtraction.analyze(data: data) else { return .unavailable }
        let pair = Pair(
            dark: Self.guideSized(ChannelLogoExtraction.prepare(analysis: analysis, providerRequestsDarkBackground: flag, theme: .dark)),
            light: Self.guideSized(ChannelLogoExtraction.prepare(analysis: analysis, providerRequestsDarkBackground: flag, theme: .light)))
        PreparedChannelLogoStore.write(pair.dark, key: darkKey)
        PreparedChannelLogoStore.write(pair.light, key: lightKey)
        insert(pair, for: identity)
        return .built
    }

    @discardableResult
    public func storeNetworkLogo(
        identity: ThemedChannelLogoIdentity, variants: [URL], knownUnprepared: Bool = false, variantData: (URL) -> Data?
    ) -> WriteOutcome {
        let flag = identity.providerRequestsDarkBackground
        let listed = Array(variants.prefix(5))
        let darkKey = PreparedChannelLogoStore.key(url: identity.url, variants: variants, providerRequestsDarkBackground: flag, theme: .dark, guideSized: true)
        let lightKey = PreparedChannelLogoStore.key(url: identity.url, variants: variants, providerRequestsDarkBackground: flag, theme: .light, guideSized: true)
        if !knownUnprepared, let pair = restored(darkKey: darkKey, lightKey: lightKey) {
            insert(pair, for: identity)
            return .restoredFromStore
        }
        let analyses = listed.compactMap { variantData($0).flatMap { ChannelLogoExtraction.analyze(data: $0) } }
        guard !analyses.isEmpty else { return .unavailable }
        func best(_ theme: ChannelLogoExtraction.Theme) -> ChannelLogoExtraction.Prepared? {
            ChannelLogoExtraction.chosenNetworkVariant(among: analyses.map {
                ChannelLogoExtraction.prepare(analysis: $0, providerRequestsDarkBackground: flag, theme: theme)
            })
        }
        guard let dark = best(.dark), let light = best(.light) else { return .unavailable }
        let pair = Pair(dark: Self.guideSized(dark), light: Self.guideSized(light))
        PreparedChannelLogoStore.write(pair.dark, key: darkKey)
        PreparedChannelLogoStore.write(pair.light, key: lightKey)
        insert(pair, for: identity)
        return .built
    }

    @discardableResult
    public func restoreFromStore(identity: ThemedChannelLogoIdentity, variants: [URL]? = nil) -> Bool {
        let flag = identity.providerRequestsDarkBackground
        let darkKey = PreparedChannelLogoStore.key(url: identity.url, variants: variants, providerRequestsDarkBackground: flag, theme: .dark, guideSized: true)
        let lightKey = PreparedChannelLogoStore.key(url: identity.url, variants: variants, providerRequestsDarkBackground: flag, theme: .light, guideSized: true)
        guard let pair = restored(darkKey: darkKey, lightKey: lightKey) else { return false }
        insert(pair, for: identity)
        return true
    }

    private func restored(darkKey: String, lightKey: String) -> Pair? {
        lock.withLock { probes += 1 }
        guard let dark = PreparedChannelLogoStore.load(key: darkKey),
              let light = PreparedChannelLogoStore.load(key: lightKey) else { return nil }
        return Pair(dark: dark, light: light)
    }

    static let guidePixelBox = CGSize(width: 480, height: 240)

    static func guideSized(_ prepared: ChannelLogoExtraction.Prepared) -> ChannelLogoExtraction.Prepared {
        guard let source = prepared.image.cgImage else { return prepared }
        let width = CGFloat(source.width), height = CGFloat(source.height)
        let scale = min(1, guidePixelBox.width / width, guidePixelBox.height / height)
        let size = CGSize(width: max(1, (width * scale).rounded()), height: max(1, (height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let png = scale < 1
            ? UIGraphicsImageRenderer(size: size, format: format).pngData { context in
                context.cgContext.interpolationQuality = .high
                prepared.image.draw(in: CGRect(origin: .zero, size: size))
            }
            : prepared.image.pngData()
        guard let image = png.flatMap(UIImage.init(data:)) else { return prepared }
        return ChannelLogoExtraction.Prepared(
            image: image, aspect: prepared.aspect, isDark: prepared.isDark, isLowQuality: prepared.isLowQuality,
            readableShare: prepared.readableShare, needsTextFallback: prepared.needsTextFallback, inkFill: prepared.inkFill)
    }

    private func insert(_ pair: Pair, for identity: ThemedChannelLogoIdentity) {
        lock.withLock {
            if pairs.updateValue(pair, forKey: identity) == nil { insertionOrder.append(identity) }
            guard pairs.count > capacity, pairs.count >= nextSweepAt else { return }
            var excess = pairs.count - capacity
            var kept: [ThemedChannelLogoIdentity] = []
            kept.reserveCapacity(insertionOrder.count)
            for candidate in insertionOrder {
                if excess > 0, !required.contains(candidate) {
                    pairs[candidate] = nil
                    excess -= 1
                } else {
                    kept.append(candidate)
                }
            }
            insertionOrder = kept
            nextSweepAt = excess > 0 ? pairs.count + 64 : 0
        }
    }
}
#endif
