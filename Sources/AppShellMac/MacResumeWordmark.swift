#if os(macOS)
import SharedRendering
import SwiftUI

struct MacWordmarkImage: View {
    let logo: MacPreparedLogo
    let bounds: CGSize
    var background: HeroBackgroundSample?
    var hero = false
    var constrainsToBounds = true

    var body: some View {
        let image = logo.image
        let tone = logo.tone
        let fitted = HeroLogoFit.fittedSize(for: CGSize(width: image.width, height: image.height),
            maxWidth: bounds.width, maxHeight: bounds.height, coverage: tone.coverage, constrainsToBounds: constrainsToBounds)
        let help = background.map { 1 - ContinueWatchingCardShape.separation(logo: tone, background: $0) }
        let halo = !hero || (background.map { tone.needsHeroHalo(on: $0) } ?? true)
        Image(decorative: image, scale: 1)
            .renderingMode(tone.isMonochrome ? .template : .original)
            .resizable().scaledToFit()
            .frame(width: fitted.width, height: fitted.height)
            .modifier(LogoToneLift(needsHelp: help, luminance: tone.luminance, active: !tone.isMonochrome))
            .modifier(LogoLegibilityHalo(active: !tone.isMonochrome && halo,
                scale: LogoLegibilityHalo.scale(forLogoHeight: fitted.height), isGentle: !hero))
    }
}

struct MacResumeWordmark: View {
    let logo: MacPreparedLogo?
    let title: String // l10n:content — provider title when no wordmark is available
    let pending: Bool
    let backdropPixels: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let backdrops = MacWordmarkSamples<HeroBackgroundSample> {
        ArtworkToneSampler.background($0, region: ContinueWatchingCardShape.logoSampleRegion)
    }

    var body: some View {
        let background = Self.backdrops.sample(for: logo == nil ? nil : backdropPixels)
        let dim = ContinueWatchingCardShape.artworkDim(logo: logo?.tone, background: background?.value)
        GeometryReader { proxy in
            let size = proxy.size
            let box = ContinueWatchingCardShape.logoBox(cardWidth: size.width,
                stage: size.height * ContinueWatchingCardShape.mirrorLine, edgeInset: 12)
            Color.black.opacity(dim)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: dim)
            Group {
                if let logo {
                    MacWordmarkImage(logo: logo, bounds: box, background: background?.value, constrainsToBounds: false)
                } else if !pending {
                    Text(verbatim: title).font(.system(size: max(17, size.width * 0.092), weight: .bold))
                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                        .shadow(color: .black.opacity(0.65), radius: 6, y: 2)
                }
            }
            .foregroundStyle(.white)
            .frame(width: box.width, height: box.height)
            .position(x: size.width / 2, y: size.height * ContinueWatchingCardShape.logoCenter)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: pending)
        }
        .task(id: background.map(ObjectIdentifier.init)) { await background?.resolve() }
    }
}

/// Each decoded bitmap owns one measurement per role, including a failed sample.
/// A lazy card can read it on first paint without keeping evicted artwork alive.
@MainActor
final class MacWordmarkSamples<Value: Sendable> {
    @MainActor @Observable
    final class Sample {
        private(set) var value: Value?
        @ObservationIgnored private weak var image: CGImage?
        @ObservationIgnored private var work: Task<Value?, Never>?
        private let measure: @Sendable (CGImage) -> Value?

        init(image: CGImage, measure: @escaping @Sendable (CGImage) -> Value?) {
            self.image = image
            self.measure = measure
        }

        func resolve() async {
            if let work {
                value = await work.value
                return
            }
            guard let image, !Task.isCancelled else { return }
            self.image = nil
            let task = Task.detached(priority: .utility) { [measure] in measure(image) }
            work = task
            value = await task.value
            work = nil
        }
    }

    private let entries = NSMapTable<CGImage, Sample>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    private let measure: @Sendable (CGImage) -> Value?

    init(measure: @escaping @Sendable (CGImage) -> Value?) {
        self.measure = measure
    }

    func sample(for image: CGImage?) -> Sample? {
        guard let image else { return nil }
        if let entry = entries.object(forKey: image) { return entry }
        let entry = Sample(image: image, measure: measure)
        entries.setObject(entry, forKey: image)
        return entry
    }
}
#endif
