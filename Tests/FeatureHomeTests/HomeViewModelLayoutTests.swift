import XCTest
import CoreModels
@testable import FeatureHome

@MainActor
final class HomeViewModelLayoutTests: XCTestCase {
    private func makeAccount() -> ResolvedAccount {
        let server = MediaServer(id: "srv", name: "Home", baseURL: URL(string: "http://host")!, provider: .jellyfin)
        let account = Account(id: "a", server: server, userID: "u", userName: "Me", deviceID: "d")
        return ResolvedAccount(account: account, provider: FakeMediaProvider(allItems: []))
    }

    func testSkeletonLayoutFallsBackToDefaultWhenStoreEmpty() {
        let vm = HomeViewModel(accounts: [makeAccount()], layoutStore: InMemoryHomeLayoutStore())
        XCTAssertEqual(vm.skeletonLayout, HomeRowKind.defaultSkeletonLayout)
    }

    func testSkeletonLayoutRestoredFromStore() {
        let persisted: [HomeRowLayout] = [
            HomeRowLayout(kind: .continueWatching, count: 3),
            HomeRowLayout(kind: .libraries, count: 5),
        ]
        let vm = HomeViewModel(accounts: [makeAccount()], layoutStore: InMemoryHomeLayoutStore(persisted))
        XCTAssertEqual(vm.skeletonLayout, persisted)
    }

    func testRememberLayoutPersistsAndUpdates() {
        let store = InMemoryHomeLayoutStore()
        let vm = HomeViewModel(accounts: [makeAccount()], layoutStore: store)
        let rendered: [HomeRowLayout] = [
            HomeRowLayout(kind: .continueWatching, count: 2),
            HomeRowLayout(kind: .recentlyAdded, count: 24),
        ]
        vm.rememberLayout(rendered)
        XCTAssertEqual(vm.skeletonLayout, rendered)
        XCTAssertEqual(store.load(), rendered)
    }

    func testRememberLayoutIsNoOpWhenUnchanged() {
        let persisted: [HomeRowLayout] = [
            HomeRowLayout(kind: .continueWatching, count: 4),
            HomeRowLayout(kind: .libraries, count: 6),
        ]
        let store = InMemoryHomeLayoutStore(persisted)
        let vm = HomeViewModel(accounts: [makeAccount()], layoutStore: store)
        vm.rememberLayout(persisted)
        XCTAssertEqual(vm.skeletonLayout, persisted)
        XCTAssertEqual(store.load(), persisted)
    }

    func testRememberLayoutPersistsWhenOnlyCountChanges() {
        let store = InMemoryHomeLayoutStore([HomeRowLayout(kind: .recentlyAdded, count: 10)])
        let vm = HomeViewModel(accounts: [makeAccount()], layoutStore: store)
        let grown: [HomeRowLayout] = [HomeRowLayout(kind: .recentlyAdded, count: 42)]
        vm.rememberLayout(grown)
        XCTAssertEqual(vm.skeletonLayout, grown)
        XCTAssertEqual(store.load(), grown)
    }
}
