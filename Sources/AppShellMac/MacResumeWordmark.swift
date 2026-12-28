#if os(macOS)
import SharedRendering
import SwiftUI

struct MacResumeWordmark: View {
    let logo: CGImage?
    let title: String // l10n:content — provider title when no wordmark is available
    let pending: Bool
    let backdropPixels: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let logos = MacWordmarkSamples<ResolvedLogoTone> { ArtworkToneSampler.logo($0) }
    static let backdrops = MacWordmarkSamples<HeroBackgroundSample> {
        ArtworkToneSampler.background($0, region: ContinueWatchingCardShape.logoSampleRegion)
    }

    var body: some View {
        let ink = Self.logos.sample(for: logo)
        let background = Self.backdrops.sample(for: logo == nil ? nil : backdropPixels)
        let tone = ink?.value
        let dim = ContinueWatchingCardShape.artworkDim(logo: tone, background: background?.value)
        let help = tone.flatMap { logo in
            background?.value.map { 1 - ContinueWatchingCardShape.separation(logo: logo, background: $0) }
        }
        GeometryReader { proxy in
            let size = proxy.size
            let box = ContinueWatchingCardShape.logoBox(cardWidth: size.width,
                stage: size.height * ContinueWatchingCardShape.mirrorLine, edgeInset: 12)
            Color.black.opacity(dim)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: dim)
            Group {
                if let logo {
                    let monochrome = tone?.isMonochrome == true
                    let fitted = HeroLogoFit.fittedSize(for: CGSize(width: logo.width, height: logo.height),
                        maxWidth: box.width, maxHeight: box.height, coverage: tone?.coverage ?? 1)
                    Image(decorative: logo, scale: 1)
                        .renderingMode(monochrome ? .template : .original)
                        .resizable().scaledToFit()
                        .frame(width: fitted.width, height: fitted.height)
                        .modifier(LogoToneLift(needsHelp: help, luminance: tone?.luminance ?? 0, active: !monochrome))
                        .modifier(LogoLegibilityHalo(active: !monochrome,
                            scale: LogoLegibilityHalo.scale(forLogoHeight: fitted.height), isGentle: true))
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
        .task(id: ink.map(ObjectIdentifier.init)) { await ink?.resolve() }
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
