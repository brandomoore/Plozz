import Foundation

public struct PlayerCastDetail: Sendable, Equatable {
    public var credits: [MediaItem]
    public var biography: String?
    public var lifeSummary: String?
    public var isComplete: Bool = false

    public init(
        credits: [MediaItem] = [],
        biography: String? = nil,
        lifeSummary: String? = nil,
        isComplete: Bool = false
    ) {
        self.credits = credits
        self.biography = biography
        self.lifeSummary = lifeSummary
        self.isComplete = isComplete
    }

    public var artworkIsComplete: Bool {
        credits.allSatisfy { !$0.artworkReferences(for: .poster).isEmpty }
    }

    public var isEmpty: Bool {
        credits.isEmpty && (biography?.isEmpty ?? true) && (lifeSummary?.isEmpty ?? true)
    }
}

public typealias PlayerCastDetailLoading =
    @MainActor @Sendable (MediaPerson) -> AsyncStream<PlayerCastDetail>
