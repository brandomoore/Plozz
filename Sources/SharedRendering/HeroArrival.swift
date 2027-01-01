#if canImport(SwiftUI)
import CoreModels
import SwiftUI

private extension EnvironmentValues {
    @Entry var settledHeroFacts: Set<String>? = nil
    @Entry var heroFactRise: CGFloat = 0
}

private struct HeroFactArrivals: ViewModifier {
    let ids: [String]
    let rise: CGFloat
    let animation: Animation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled: Set<String>?

    func body(content: Content) -> some View {
        content
            .environment(\.settledHeroFacts, settled)
            .environment(\.heroFactRise, reduceMotion ? 0 : rise)
            .onChange(of: ids, initial: true) { _, ids in
                withAnimation(settled == nil || reduceMotion ? nil : animation) { settled = Set(ids) }
            }
    }
}

private struct HeroFactArrival: ViewModifier {
    let id: String
    @Environment(\.settledHeroFacts) private var settled
    @Environment(\.heroFactRise) private var rise

    func body(content: Content) -> some View {
        let shown = settled?.contains(id) ?? true
        content.opacity(shown ? 1 : 0).offset(y: shown ? 0 : rise)
    }
}

public extension View {
    /// Fades in scores and formats that arrive after the hero is on screen. Put it on a view
    /// that outlives the row, which appears only once it has something to show.
    func heroFactArrivals(ratings: [ExternalRating], familyGuidanceAge: Double?, badges: [MediaBadge],
                          rise: CGFloat = 0, animation: Animation = .easeInOut(duration: 0.18)) -> some View {
        modifier(HeroFactArrivals(
            ids: ratings.map(\.id) + badges.map(\.id) + (familyGuidanceAge == nil ? [] : [HeroFactID.familyGuidance]),
            rise: rise, animation: animation
        ))
    }

    func heroFactArrival(_ id: String) -> some View {
        modifier(HeroFactArrival(id: id))
    }
}

public enum HeroFactID {
    public static let familyGuidance = "family-guidance"
}
#endif
