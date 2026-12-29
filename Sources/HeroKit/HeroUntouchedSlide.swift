/// The slide a hero carousel moved to on its own and the viewer hasn't acted on.
///
/// Preparing Play costs the server a lookup, so an idle carousel must not cause
/// one for every slide it passes. The first slide and any slide the viewer pages
/// to or interacts with are fair game.
package struct HeroUntouchedSlide: Equatable, Sendable {
    private var id: String?

    package init() {}

    package mutating func arrive(at id: String, automatically: Bool) {
        self.id = automatically ? id : nil
    }

    package mutating func viewerActed() {
        id = nil
    }

    package func allowsPreparation(of id: String) -> Bool {
        self.id != id
    }
}
