#if canImport(SwiftUI)
import CoreModels
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Static mesh design adapted from tresby's Ambient theme (Plozz PR #75).
/// Only palette changes crossfade; there is no display-clock or drifting mesh.
public struct AmbientGradientBackground: View {
    public static let fullscreenHeroTintSaturation = 0.5
    let palette: ThemePalette
    var tint: [Color]?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.artworkGradientTintSaturation) private var tintSaturation
    @Environment(\.plozzPrefersFlatCompositing) private var prefersFlatCompositing
    #if os(tvOS)
    @Environment(\.ambientBackdropModel) private var ambient
    #endif

    public init(palette: ThemePalette, tint: [Color]? = nil) {
        self.palette = palette
        self.tint = tint
    }

    private var restoresPaletteWithoutAnimation: Bool {
        #if os(tvOS)
        reduceMotion || DetailTransitionNavigation.isRestoringSourcePage
        #else
        reduceMotion
        #endif
    }

    public var body: some View {
        let colors = Self.meshColors(tint: tint, palette: palette, tintSaturation: tintSaturation)
        Self.mesh(colors: colors)
            #if os(tvOS)
            .background {
                if let ambient {
                    NativeGradientViewport(
                        surface: ambient.cardSurface,
                        style: .init(colors: colors, palette: palette),
                        reduceMotion: restoresPaletteWithoutAnimation
                    )
                }
            }
            #endif
            // Legacy hardware renders the static mesh once per palette change:
            // an animated crossfade re-rasterizes the full-screen 3×3 mesh on
            // every frame for 0.8 s, competing with focus and row motion.
            .animation(
                Self.animatesPaletteChange(
                    restoresWithoutAnimation: restoresPaletteWithoutAnimation,
                    prefersFlatCompositing: prefersFlatCompositing
                ) ? .easeInOut(duration: 0.8) : nil,
                value: colors
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: colors, initial: true) { _, colors in
                #if canImport(UIKit)
                HeroArtDiagnostics.emit(
                    "palette mesh theme=\(palette) source=\(tint?.isEmpty == false ? "artwork" : "stock") "
                    + "input=\(ArtworkPaletteDiagnostics.colors(tint)) output=\(ArtworkPaletteDiagnostics.colors(colors))"
                )
                #endif
            }
    }

    static func animatesPaletteChange(restoresWithoutAnimation: Bool, prefersFlatCompositing: Bool) -> Bool {
        !restoresWithoutAnimation && !prefersFlatCompositing
    }

    static func mesh(colors: [Color], points: [SIMD2<Float>] = AmbientGradientBackground.points) -> MeshGradient {
        MeshGradient(width: 3, height: 3, points: points, colors: colors, smoothsColors: true)
    }

    fileprivate static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0],
        [0, 0.5], [0.58, 0.55], [1, 0.45],
        [0, 1], [0.45, 1], [1, 1]
    ]

    private static let dark: [(Double, Double, Double)] = [
        (0.196, 0.227, 0.251), (0.188, 0.208, 0.235), (0.212, 0.208, 0.220),
        (0.192, 0.216, 0.231), (0.165, 0.163, 0.165), (0.190, 0.182, 0.176),
        (0.165, 0.149, 0.114), (0.129, 0.129, 0.118), (0.149, 0.165, 0.149)
    ]
    private static let light: [(Double, Double, Double)] = [
        (0.86, 0.89, 0.93), (0.88, 0.90, 0.93), (0.91, 0.90, 0.91),
        (0.88, 0.90, 0.92), (0.93, 0.93, 0.93), (0.92, 0.91, 0.90),
        (0.91, 0.89, 0.84), (0.94, 0.94, 0.92), (0.89, 0.92, 0.89)
    ]
    private static let tintSlots = [0, 0, 1, 0, 1, 1, 2, 2, 3]

    static func meshColors(tint: [Color]?, palette: ThemePalette, tintSaturation: Double = 1) -> [Color] {
        let stock = palette.isLight ? light : dark
        let brightnessScale = (palette.isLight ? 1.0 : (palette == .pureBlack ? 0.32 : 0.88))
            * palette.backgroundGradientIntensity
        return stock.indices.map { index in
            let stop = stock[index]
            let fallback = Color(
                red: stop.0 * brightnessScale, green: stop.1 * brightnessScale, blue: stop.2 * brightnessScale
            )
            guard let tint, !tint.isEmpty else { return fallback }
            #if canImport(UIKit)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(tint[tintSlots[index] % tint.count])
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
                return fallback
            }
            let value = max(stop.0, stop.1, stop.2)
            return Color(
                hue: Double(hue),
                saturation: (palette.isLight ? Double(min(saturation, 0.6)) * 0.3 : Double(min(saturation, 0.75)) * 0.8)
                    * tintSaturation,
                brightness: palette.isLight ? value : min(value * 1.25, 0.36) * brightnessScale
            )
            #else
            return fallback
            #endif
        }
    }
}

struct AmbientArtworkKey: Hashable, Sendable {
    let id: String
    let reference: ArtworkReference
    var variant: ArtworkImageVariant = .heroBackdrop
}

@MainActor @Observable
final class AmbientBackdropModel {
    private(set) var colors: [Color]?
    #if os(tvOS)
    @ObservationIgnored let cardSurface = NativeGradientCardSurface()
    #endif
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var cache: [AmbientArtworkKey: [Color]] = [:]
    @ObservationIgnored private var order: [AmbientArtworkKey] = []

    func update(
        owner: UUID, key: AmbientArtworkKey?,
        delay: Duration = .milliseconds(180),
        sample: @Sendable () async -> [Color]?
    ) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let ticket = generation
        self.owner = owner
        trace("request", key: key, ticket: ticket)
        guard let key else { colors = nil; trace("stock-no-source", key: nil, ticket: ticket); return }
        if let cached = cache[key] {
            colors = cached
            trace("cache-hit", key: key, ticket: ticket)
            return
        }
        do { try await Task.sleep(for: delay) } catch { return }
        guard !Task.isCancelled, generation == ticket else { return }
        let result = await sample()
        guard !Task.isCancelled, generation == ticket else { return }
        guard let resolved = result, !resolved.isEmpty else {
            colors = nil
            trace("stock-sample-failed", key: key, ticket: ticket)
            return
        }
        if cache[key] == nil { order.append(key) }
        cache[key] = resolved
        while order.count > 24 { cache.removeValue(forKey: order.removeFirst()) }
        colors = resolved
        trace("applied", key: key, ticket: ticket)
    }

    func release(owner: UUID) {
        guard self.owner == owner else { return }
        generation &+= 1
        self.owner = nil
        colors = nil
        trace("released", key: nil, ticket: generation)
    }

    private func trace(_ event: String, key: AmbientArtworkKey?, ticket: Int) {
        #if canImport(UIKit)
        HeroArtDiagnostics.emit(
            "palette ambient event=\(event) owner=\(owner?.uuidString ?? "none") generation=\(ticket) "
            + "item=\(HandoffDiagnostics.correlationID(key?.id)) key=\(ArtworkPaletteDiagnostics.keyID(key)) "
            + "colors=\(ArtworkPaletteDiagnostics.colors(colors))"
        )
        #endif
    }
}

enum AmbientPaletteSampler {
    #if canImport(UIKit)
    private actor Worker {
        func extract(_ image: UIImage, reference: ArtworkReference, key: AmbientArtworkKey?, source: String) -> [Color] {
            guard !Task.isCancelled else { return [] }
            let colors = ArtworkColorExtractor.palette(from: image, maxColors: 4)
            HeroArtDiagnostics.emit(
                "palette sample item=\(HandoffDiagnostics.correlationID(key?.id)) key=\(ArtworkPaletteDiagnostics.keyID(key)) "
                + "source=\(source) reference=\(ArtworkPaletteDiagnostics.referenceID(reference)) "
                + "\(ArtworkPaletteDiagnostics.imageSummary(image)) colors=\(ArtworkPaletteDiagnostics.colors(colors))"
            )
            return colors
        }
    }
    private static let worker = Worker()
    #endif

    #if canImport(UIKit)
    static func sample(_ displayed: DisplayedHeroArtwork) async -> [Color]? {
        guard !Task.isCancelled else { return nil }
        return await worker.extract(
            displayed.artwork.image, reference: displayed.artwork.reference,
            key: displayed.key, source: "displayed"
        )
    }
    #endif
}

private struct GradientBackgroundsKey: EnvironmentKey {
    static let defaultValue = ThemeSettingsStore.defaultGradientEnabled
}

private struct AmbientBackdropModelKey: EnvironmentKey {
    static let defaultValue: AmbientBackdropModel? = nil
}

private struct ArtworkGradientTintSaturationKey: EnvironmentKey {
    static let defaultValue = 1.0
}

@MainActor @Observable
final class HomeAmbientPalette {
    var tint: [Color]?
}

extension EnvironmentValues {
    @Entry var homeAmbientBackdrop: HomeAmbientPalette?

    var artworkGradientTintSaturation: Double {
        get { self[ArtworkGradientTintSaturationKey.self] }
        set { self[ArtworkGradientTintSaturationKey.self] = newValue }
    }

    var ambientBackdropModel: AmbientBackdropModel? {
        get { self[AmbientBackdropModelKey.self] }
        set { self[AmbientBackdropModelKey.self] = newValue }
    }
}

public extension EnvironmentValues {
    var gradientBackgroundsEnabled: Bool {
        get { self[GradientBackgroundsKey.self] }
        set { self[GradientBackgroundsKey.self] = newValue }
    }
}

public extension View {
    /// Share only Home's existing artwork palette with companion screens in this account/profile scope.
    func homeAmbientGradientScope(_ key: String) -> some View {
        modifier(HomeAmbientGradientScope(key: key))
    }

    /// Scope the tint and its cache to one page identity, never the app root.
    func artworkGradientBackground(
        scope: ObjectIdentifier, isVisible: Bool, tintSaturation: Double = 1, isHome: Bool = false
    ) -> some View {
        modifier(ArtworkGradientHost(scope: scope, isVisible: isVisible, tintSaturation: tintSaturation, isHome: isHome))
    }
}

private struct HomeAmbientGradientScope: ViewModifier {
    let key: String
    @State private var models = LazyViewState<HomeAmbientPalette>()

    func body(content: Content) -> some View {
        content.environment(\.homeAmbientBackdrop, models.value(forKey: key) { HomeAmbientPalette() })
    }
}

/// A quietly drifting version of the active Home palette, without requesting an image or starting Home.
public struct HomeAmbientMeshBackground: View {
    let isActive: Bool
    @Environment(\.homeAmbientBackdrop) private var home
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase

    public init(isActive: Bool) { self.isActive = isActive }

    public var body: some View {
        if enabled {
            let tint = home?.tint
            let colors = Self.colors(tint: tint, palette: palette)
            Group {
                if isActive && phase == .active && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 15)) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        var points = AmbientGradientBackground.points
                        points[4] += SIMD2(Float(sin(t / 9)) * 0.12, Float(cos(t / 13)) * 0.10)
                        points[1].x += Float(sin(t / 14)) * 0.10
                        points[7].x += Float(cos(t / 11)) * 0.10
                        return AmbientGradientBackground.mesh(colors: colors, points: points)
                    }
                } else {
                    AmbientGradientBackground.mesh(colors: colors)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    static func colors(tint: [Color]?, palette: ThemePalette) -> [Color] {
        var colors = AmbientGradientBackground.meshColors(
            tint: tint, palette: palette, tintSaturation: AmbientGradientBackground.fullscreenHeroTintSaturation)
        if tint?.isEmpty != false {
            colors[0] = colors[0].mix(with: ThemePalette.brandBlue, by: palette == .pureBlack ? 0.02 : 0.09)
        }
        return colors
    }
}

private struct ArtworkGradientHost: ViewModifier {
    let scope: ObjectIdentifier
    let isVisible: Bool
    let tintSaturation: Double
    let isHome: Bool
    @Environment(\.homeAmbientBackdrop) private var home
    @State private var model = AmbientBackdropModel()
    #if canImport(UIKit)
    @State private var artwork = HeroArtworkDisplayState()
    #endif

    func body(content: Content) -> some View {
        content
            .background {
                ArtworkGradientPaint(model: model, isVisible: isVisible, home: isHome ? home : nil)
                    #if canImport(UIKit)
                    .environment(\.heroArtworkDisplayState, artwork)
                    #endif
            }
            .environment(\.ambientBackdropModel, model)
            .environment(\.artworkGradientTintSaturation, tintSaturation)
            #if canImport(UIKit)
            .environment(\.heroArtworkDisplayState, artwork)
            #endif
            .onChange(of: scope) { _, _ in
                model = AmbientBackdropModel()
                #if canImport(UIKit)
                artwork = HeroArtworkDisplayState()
                #endif
            }
    }
}

private struct ArtworkGradientPaint: View {
    let model: AmbientBackdropModel
    let isVisible: Bool
    let home: HomeAmbientPalette?
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var enabled
    #if canImport(UIKit)
    @Environment(\.heroArtworkDisplayState) private var artwork
    @State private var owner = UUID()
    private struct Request: Hashable {
        let model: ObjectIdentifier
        let key: AmbientArtworkKey?
    }
    #endif

    var body: some View {
        if enabled {
            // Hold the last resolved palette while the surface is off screen.
            // `tint: isVisible ? model.colors : nil` cleared it, so every return — a
            // background reopen or a navigation pop — animated the whole-screen
            // background to the stock palette and then back to the artwork tint:
            // two 0.8s crossfades the viewer reads as "the page rendered again".
            // The tint is presentation, not a live readout, so it is held until a
            // different slide is actually displayed.
            AmbientGradientBackground(palette: palette, tint: model.colors)
                #if canImport(UIKit)
                .task(id: Request(model: ObjectIdentifier(model), key: isVisible ? artwork?.displayed?.key : nil)) {
                    // Do not sample — or clear — while the surface is covered. On the
                    // phone each slide's backdrop arrives separately, so re-sampling
                    // per visibility change also re-tinted the page once per artwork
                    // that landed while it was being dismissed.
                    guard isVisible, let displayed = artwork?.displayed else { return }
                    await model.update(owner: owner, key: displayed.key) {
                        await AmbientPaletteSampler.sample(displayed)
                    }
                    if !Task.isCancelled { home?.tint = model.colors }
                }
                #endif
        }
    }
}
#endif
