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
