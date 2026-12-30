import XCTest
@testable import CoreModels

@MainActor
final class ProfileRecencyTests: XCTestCase {

    private func makeModel() -> ProfilesModel {
        let suite = "ProfileRecencyTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ProfilesModel(store: ProfileStore(defaults: defaults))
    }

    func testFallsBackToCreationOrderWhenNothingHasBeenUsed() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        let b = model.add(name: "B", activeAccountIDs: [])

        let ordered = model.profilesByRecency.map(\.id)
        XCTAssertEqual(ordered, [ProfileStore.defaultProfileID, a.id, b.id])
    }

    func testMostRecentlyUsedComesFirst() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        let b = model.add(name: "B", activeAccountIDs: [])

        model.select(a.id)
        model.select(b.id)

        XCTAssertEqual(model.profilesByRecency.first?.id, b.id, "last one opened leads")
    }

    func testUsedProfilesSortAheadOfNeverUsedOnes() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        _ = model.add(name: "B", activeAccountIDs: [])

        model.select(a.id)

        let ordered = model.profilesByRecency.map(\.id)
        XCTAssertEqual(ordered.first, a.id)
        XCTAssertEqual(ordered.count, 3)
    }

    func testReSelectingMovesAProfileBackToTheFront() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        let b = model.add(name: "B", activeAccountIDs: [])

        model.select(a.id)
        model.select(b.id)
        XCTAssertEqual(model.profilesByRecency.first?.id, b.id)

        model.select(a.id)
        XCTAssertEqual(model.profilesByRecency.first?.id, a.id)
    }

    func testOrderingIsAPermutation() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        let b = model.add(name: "B", activeAccountIDs: [])
        model.select(b.id)

        XCTAssertEqual(Set(model.profilesByRecency.map(\.id)), Set(model.profiles.map(\.id)))
        XCTAssertEqual(model.profilesByRecency.count, model.profiles.count)
        XCTAssertTrue(model.profilesByRecency.contains { $0.id == a.id })
    }

    func testRemovedProfilesAreDroppedFromTheRecencyMap() {
        let model = makeModel()
        let a = model.add(name: "A", activeAccountIDs: [])
        let b = model.add(name: "B", activeAccountIDs: [])
        model.select(a.id)
        model.remove(a.id)
        model.select(b.id)

        XCTAssertFalse(model.profilesByRecency.contains { $0.id == a.id })
        XCTAssertEqual(model.profilesByRecency.first?.id, b.id)
    }
}
