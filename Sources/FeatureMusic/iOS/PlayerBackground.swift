// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI
import CoreModels
import CoreUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Style

enum PlayerBackgroundStyle: String, CaseIterable, Sendable {
    case adaptive
    case oled
    case theme
    case dark

    init(appearance: MusicPlayerAppearance) {
        switch appearance {
        case .artwork, .matchTheme: self = .adaptive
        case .pureBlack: self = .oled
        case .dark: self = .dark
        case .light: self = .theme
        }
    }
    var storageValue: String { rawValue }
    static let storageKey = "playerBackgroundStyle"
    static let `default`: PlayerBackgroundStyle = .adaptive
}

// MARK: - Sampled color grid

struct ArtworkColorGrid: Equatable {
    static let dim = 3
    var colors: [Color]           // count == dim*dim, row-major (top→bottom)

    var isValid: Bool { colors.count == Self.dim * Self.dim }
}

enum ArtworkPalette {
    enum Tuning {
        static var sampleDim: Int { PlayerArtworkPalette.Tuning.sampleDim }

        static let driftAmplitude: Float = 0.16
        static let driftCenterBoost: Float = 1.4
        static let driftHorizontalScale: Float = 0.3
    }

    static func grid(for artwork: ArtworkRef?, backend: (MusicPlayerArtworkResolver)?, seed: String) async -> ArtworkColorGrid {
        #if canImport(UIKit)
        if let artwork, let backend,
           let url = backend.artworkURL(for: artwork, size: 240),
           let image = await ArtworkImageLoader.shared.image(for: url),
           let colors = image.mozzColorGrid(dim: ArtworkColorGrid.dim) {
            return ArtworkColorGrid(colors: colors)
        }
        #endif
        return seedGrid(seed)
    }

    static func cachedGrid(for artwork: ArtworkRef?, backend: (MusicPlayerArtworkResolver)?, seed: String) -> ArtworkColorGrid? {
        #if canImport(UIKit)
        if let artwork, let backend,
           let url = backend.artworkURL(for: artwork, size: 240),
           let image = ArtworkImageLoader.shared.cached(url),
           let colors = image.mozzColorGrid(dim: ArtworkColorGrid.dim) {
            return ArtworkColorGrid(colors: colors)
        }
        #endif
        return nil
    }

    static func seedGrid(_ seed: String) -> ArtworkColorGrid {
        ArtworkColorGrid(colors: MusicBackdropPalette.fallbackColors(seed: seed))
    }
}

// MARK: - Backdrop view

@MainActor
final class LowPowerModeObserver: ObservableObject {
    @Published private(set) var isLowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

struct PlayerBackdrop: View {
    let style: PlayerBackgroundStyle
    let grid: ArtworkColorGrid?
    var animated: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var power = LowPowerModeObserver()
    @State private var driftStart: Date?

    var body: some View {
        switch style {
        case .oled:
            Color.black
        case .theme:
            MusicPlayerAppearance.light.neutralBackground
        case .dark:
            MusicPlayerAppearance.dark.neutralBackground
        case .adaptive:
            adaptive
        }

    }

    private var drift: Bool { animated && !reduceMotion && !power.isLowPower }
    private static let driftRampDuration: TimeInterval = 0.9

    private var useMesh: Bool {
        if #available(iOS 18.0, macOS 15.0, *) {
            return !power.isLowPower && !reduceMotion
        }
        return false
    }

    @ViewBuilder private var adaptive: some View {
        let colors = (grid?.isValid == true ? grid!.colors : ArtworkPalette.seedGrid("mozz").colors)
        ZStack {
            (colors.min(by: { $0.mozzLuminance < $1.mozzLuminance }) ?? .black)
                .ignoresSafeArea()

            if useMesh, #available(iOS 18.0, macOS 15.0, *), colors.count == 9 {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !drift)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    MeshGradient(width: 3, height: 3, points: meshPoints(t, ramp: driftRamp(at: ctx.date)), colors: colors)
                }
                .onChange(of: drift, initial: true) { _, on in
                    driftStart = on ? Date() : nil
                }
            } else {
                staticGradient(colors)
            }

            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.30), location: 0.0),
                    .init(color: .clear, location: 0.18),
                    .init(color: .clear, location: 0.62),
                    .init(color: .black.opacity(0.38), location: 1.0),
                ],
                startPoint: .top, endPoint: .bottom)
        }
    }

    private func driftRamp(at now: Date) -> Float {
        guard drift, let start = driftStart else { return 0 }
        let x = min(max(now.timeIntervalSince(start) / Self.driftRampDuration, 0), 1)
        return Float(x * x * (3 - 2 * x))
    }

    @ViewBuilder private func staticGradient(_ colors: [Color]) -> some View {
        let stops: [Color] = colors.count == 9
            ? [colors[1], colors[4], colors[7]]   // top-center, center, bottom-center
            : [colors.first ?? .black, colors.last ?? .black]
        LinearGradient(colors: stops, startPoint: .top, endPoint: .bottom)
    }

    private func meshPoints(_ t: TimeInterval, ramp: Float) -> [SIMD2<Float>] {
        let ay: Float = (drift ? ArtworkPalette.Tuning.driftAmplitude : 0) * ramp
        let ax = ay * ArtworkPalette.Tuning.driftHorizontalScale
        let cy = ay * ArtworkPalette.Tuning.driftCenterBoost
        func s(_ speed: Double, _ phase: Double) -> Float { Float(sin(t * speed + phase)) }
        return [
            SIMD2(0, 0),
            SIMD2(0.5 + ax * s(0.13, 0.0), 0),
            SIMD2(1, 0),
            SIMD2(0, 0.5 + ay * s(0.11, 1.3)),
            SIMD2(0.5 + ax * s(0.15, 2.0), 0.5 + cy * s(0.09, 0.5)),
            SIMD2(1, 0.5 + ay * s(0.12, 3.1)),
            SIMD2(0, 1),
            SIMD2(0.5 + ax * s(0.10, 4.2), 1),
            SIMD2(1, 1),
        ]
    }
}

public struct MusicPlayerStylePreview: View {
    let appearance: MusicPlayerAppearance
    private let cornerRadius: CGFloat
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    public init(appearance: MusicPlayerAppearance, cornerRadius: CGFloat = PlozzTheme.Metrics.Radius.content) {
        self.appearance = appearance
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let resolved = appearance.resolved(palette: palette, gradientEnabled: gradientEnabled)
        MusicPlayerPreview(isLight: resolved == .light, cornerRadius: cornerRadius) {
            PlayerBackdrop(
                style: PlayerBackgroundStyle(appearance: resolved),
                grid: Self.previewGrid, animated: false
            )
        }
    }

    static var previewGrid: ArtworkColorGrid {
        let colors = MusicPlayerPreview<Color>.artworkColors
        return ArtworkColorGrid(colors: [
            colors[0], colors[0], colors[1],
            colors[0], colors[1], colors[1],
            colors[1], colors[1], colors[1]
        ])
    }
}

// MARK: - Sampling helpers

extension Color {
    var mozzLuminance: Double {
        #if canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        return Double(0.299 * r + 0.587 * g + 0.114 * b)
        #else
        return 0
        #endif
    }
}

#if canImport(UIKit)
extension UIImage {
    func mozzColorGrid(dim: Int) -> [Color]? {
        guard let pixels = mozzSampledRGBA() else { return nil }
        let side = ArtworkPalette.Tuning.sampleDim
        guard let tones = PlayerArtworkPalette.tones(
            rgba: pixels, width: side, height: side
        ) else { return nil }

        let top = Color(tones.top), middle = Color(tones.middle), bottom = Color(tones.bottom)
        return [top, top, top,
                middle, middle, middle,
                bottom, bottom, bottom]
    }

    private func mozzSampledRGBA() -> [UInt8]? {
        guard let cg = cgImage else { return nil }
        let dim = ArtworkPalette.Tuning.sampleDim
        let bytesPerRow = dim * 4
        var px = [UInt8](repeating: 0, count: dim * bytesPerRow)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &px, width: dim, height: dim, bitsPerComponent: 8,
            bytesPerRow: bytesPerRow, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dim, height: dim))
        return px
    }
}

extension Color {
    init(_ tone: PlayerArtworkPalette.Tone) {
        self.init(red: tone.red, green: tone.green, blue: tone.blue)
    }
}

#endif

#endif
