#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class ProfileBackgroundPalettes {
    private var cache: [String: [Color]] = [:]
    /// Palette lookup mutates this set during SwiftUI body evaluation. Observing it would
    /// publish a change during the same view update.
    @ObservationIgnored private var inFlight: Set<String> = []

    func palette(for profile: Profile) -> [Color] {
        if hasPhoto(profile) {
            let key = photoKey(for: profile)
            if let cached = key.flatMap({ cache[$0] }) { return cached }
            schedulePhotoExtractionIfNeeded(for: profile)
            return []
        }

        if let emoji = profile.avatarEmoji?.trimmingCharacters(in: .whitespaces),
           !emoji.isEmpty {
            let key = emojiKey(
                emoji,
                backgroundColorIndex: profile.avatarEmojiColorIndex
            )
            if let cached = cache[key] { return cached }
            scheduleEmojiExtractionIfNeeded(
                emoji,
                backgroundColorIndex: profile.avatarEmojiColorIndex
            )
            return []
        }

        return Self.harmonized(ProfileTileColor.color(forIndex: profile.clampedColorIndex))
    }

    private func hasPhoto(_ profile: Profile) -> Bool {
        guard let raw = profile.avatarImageURL?.trimmingCharacters(in: .whitespaces) else { return false }
        return !raw.isEmpty
    }

    private func photoKey(for profile: Profile) -> String? {
        guard let raw = profile.avatarImageURL?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        return "photo:\(raw)"
    }

    static func harmonized(_ base: Color) -> [Color] {
        #if canImport(UIKit)
        let ui = UIColor(base)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a) else {
            return [base, base, base, base]
        }
        func make(_ dh: CGFloat, _ ds: CGFloat, _ db: CGFloat) -> Color {
            Color(hue: Double((h + dh).truncatingRemainder(dividingBy: 1.0) + (h + dh < 0 ? 1 : 0)),
                  saturation: Double(min(max(s + ds, 0), 1)),
                  brightness: Double(min(max(b + db, 0), 1)))
        }
        return [
            make(0.0,  0.05,  0.06),   // the base, a touch richer
            make(0.05, 0.00,  0.12),   // warmer/lighter neighbour
            make(-0.05, 0.04, -0.06),  // cooler/deeper neighbour
            make(0.10, -0.05, 0.16)    // bright far accent
        ]
        #else
        return [base, base, base, base]
        #endif
    }

    private func schedulePhotoExtractionIfNeeded(for profile: Profile) {
        #if canImport(UIKit)
        guard
            let raw = profile.avatarImageURL?.trimmingCharacters(in: .whitespaces),
            !raw.isEmpty,
            let url = URL(string: raw)
        else { return }
        let key = "photo:\(raw)"
        guard cache[key] == nil, !inFlight.contains(key) else { return }

        inFlight.insert(key)
        Task { [weak self] in
            guard let image = await ArtworkImageCache.shared.image(for: url, variant: .musicThumbnail) else {
                self?.inFlight.remove(key)
                return
            }
            let colors = await Task.detached(priority: .utility) {
                ArtworkColorExtractor.palette(from: image, maxColors: 4)
            }.value

            guard let self else { return }
            self.inFlight.remove(key)
            if !colors.isEmpty {
                self.cache[key] = colors
            }
        }
        #endif
    }

    private func emojiKey(
        _ emoji: String,
        backgroundColorIndex: Int?
    ) -> String {
        "emoji:\(emoji):background:\(backgroundColorIndex.map(String.init) ?? "neutral")"
    }

    private func scheduleEmojiExtractionIfNeeded(
        _ emoji: String,
        backgroundColorIndex: Int?
    ) {
        #if canImport(UIKit)
        let key = emojiKey(
            emoji,
            backgroundColorIndex: backgroundColorIndex
        )
        guard cache[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)

        Task { [weak self] in
            let renderer = ImageRenderer(
                content: Text(verbatim: emoji)
                    .font(.system(size: 104))
                    .frame(width: 144, height: 144)
            )
            renderer.scale = 2
            renderer.isOpaque = false
            guard let image = renderer.uiImage else {
                self?.inFlight.remove(key)
                return
            }
            let colors = await Task.detached(priority: .utility) {
                ArtworkColorExtractor.palette(from: image, maxColors: 4)
            }.value

            guard let self else { return }
            self.inFlight.remove(key)
            if !colors.isEmpty {
                self.cache[key] = self.weightedEmojiPalette(
                    extracted: colors,
                    backgroundColorIndex: backgroundColorIndex
                )
            }
        }
        #endif
    }

    private func weightedEmojiPalette(
        extracted colors: [Color],
        backgroundColorIndex: Int?
    ) -> [Color] {
        #if canImport(UIKit)
        let vivid = colors.filter { color in
            var hue: CGFloat = 0
            var saturation: CGFloat = 0
            var brightness: CGFloat = 0
            var alpha: CGFloat = 0
            guard UIColor(color).getHue(
                &hue,
                saturation: &saturation,
                brightness: &brightness,
                alpha: &alpha
            ) else { return false }
            return saturation >= 0.22 && brightness >= 0.16 && brightness <= 0.94
        }
        let identity = vivid.isEmpty ? colors : vivid
        guard let dominant = identity.first else { return [] }
        let secondary = identity.dropFirst().first ?? dominant
        let tertiary = identity.dropFirst(2).first ?? secondary
        let support = backgroundColorIndex.map {
            ProfileTileColor.color(forIndex: $0)
        } ?? tertiary

        return [
            dominant,  // mesh centre
            secondary,
            dominant,
            support,   // chosen emoji-disc colour, if any
            dominant
        ]
        #else
        return colors
        #endif
    }
}

struct ProfileBackgroundGradient: View {
    let profile: Profile?
    var focal: UnitPoint = .center

    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ProfileBackgroundPalettes.self) private var palettes

    @State private var appeared = false
    @State private var motionStarted = false

    var body: some View {
        GeometryReader { proxy in
            LiquidArtworkBackground(
                palette: resolvedColors,
                animate: !reduceMotion && motionStarted,
                style: .pureBlack,
                paletteCrossfade: 1.8,
                showsBackdrop: false
            )
            .mask { glowMask(in: proxy.size) }
            .animation(.easeOut(duration: 0.6), value: focal)
        }
        .ignoresSafeArea()
        .opacity(appeared ? 1 : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.9)) { appeared = true }
            guard !reduceMotion else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(900))
                motionStarted = true
            }
        }
    }

    private func glowMask(in size: CGSize) -> some View {
        let radius = max(size.width, size.height) * 0.95
        let dim = dimFactor
        return RadialGradient(
            stops: [
                .init(color: .white.opacity(0.50 * dim), location: 0.0),
                .init(color: .white.opacity(0.30 * dim), location: 0.5),
                .init(color: .white.opacity(0.14 * dim), location: 1.0)
            ],
            center: focal,
            startRadius: 0,
            endRadius: radius
        )
        .ignoresSafeArea()
    }

    private var dimFactor: Double {
        if palette == .pureBlack { return 1.0 }
        if colorScheme == .light { return 1.0 }
        return 0.55
    }

    private var resolvedColors: [Color] {
        guard let profile else { return [] }
        return palettes.palette(for: profile)
    }
}
#endif
