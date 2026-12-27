import Foundation

/// One Home/profile generation. Never persist or share this across Home owners.
public final class HomeRecommendationScope: Sendable {
    @TaskLocal public static var current: HomeRecommendationScope?
    @TaskLocal public static var refreshRequested = false
    /// Artwork and hero metadata reads don't render episode-count badges.
    @TaskLocal package static var isPreparingHero = false
    public let id = UUID()
    package let mdbListHome: MDBListHomeContext?
    package let pendingMDBListHome: (@MainActor @Sendable () async throws -> MDBListHomeContext?)?
    private let state: State

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var revision = UUID()
        var active = true
    }

    public init(mdbListHome: MDBListHomeContext? = nil) {
        state = State()
        self.mdbListHome = mdbListHome
        pendingMDBListHome = nil
    }

    /// A new catalog reader must not cancel in-flight server recommendations.
    /// Both readers still retire together when the viewer leaves.
    package init(
        sharingLifetimeOf owner: HomeRecommendationScope, mdbListHome: MDBListHomeContext? = nil,
        pendingMDBListHome: (@MainActor @Sendable () async throws -> MDBListHomeContext?)? = nil
    ) {
        state = owner.state
        self.mdbListHome = mdbListHome
        self.pendingMDBListHome = pendingMDBListHome
    }

    public var revision: UUID { state.lock.withLock { state.revision } }
    public var isActive: Bool { state.lock.withLock { state.active } }

    /// Also fences in-flight reads when history or library access changes.
    public func refresh() { state.lock.withLock { state.revision = UUID() } }

    public func invalidate() {
        state.lock.withLock {
            state.active = false
            state.revision = UUID()
        }
    }
}
