import XCTest
import CoreModels
@testable import FeatureHome

@MainActor
final class HomeViewModelLoadIfNeededTests: XCTestCase {
    private func makeViewModel(
        provider: FakeMediaProvider,
        currentDisabled: @escaping () -> Set<String>
    ) -> HomeViewModel {
        let server = MediaServer(id: "srv", name: "Home", baseURL: URL(string: "http://host")!, provider: .jellyfin)
        let account = Account(id: "a", server: server, userID: "u", userName: "Me", deviceID: "d")
        let resolved = ResolvedAccount(account: account, provider: provider)
        return HomeViewModel(
            accounts: [resolved],
            layoutStore: InMemoryHomeLayoutStore(),
            currentVisibility: { HomeLibraryVisibility(disabledKeys: currentDisabled()) }
        )
    }

    func testReappearanceWithSameVisibilityDoesNotReload() async {
        let provider = FakeMediaProvider(allItems: [])
        let vm = makeViewModel(provider: provider) { [] }

        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: []))
        XCTAssertEqual(provider.librariesCallCount, 1)

        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: []))
        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: []))
        XCTAssertEqual(provider.librariesCallCount, 1)
    }

    func testVisibilityChangeTriggersReload() async {
        var disabled: Set<String> = []
        let provider = FakeMediaProvider(allItems: [])
        let vm = makeViewModel(provider: provider) { disabled }

        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: disabled))
        XCTAssertEqual(provider.librariesCallCount, 1)

        disabled = ["a:lib1"]
        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: disabled))
        XCTAssertEqual(provider.librariesCallCount, 2)

        await vm.loadIfNeeded(for: HomeLibraryVisibility(disabledKeys: disabled))
        XCTAssertEqual(provider.librariesCallCount, 2)
    }

    func testPreparedServerLayoutDoesNotRepeatLoadButAnExternalLayoutChangeDoes() async {
        var visibility = HomeLibraryVisibility.default
        let provider = FakeMediaProvider(allItems: [])
        let server = MediaServer(id: "srv", name: "Home", baseURL: URL(string: "http://host")!, provider: .jellyfin)
        let account = Account(id: "a", server: server, userID: "u", userName: "Me", deviceID: "d")
        var preparations = 0
        let vm = HomeViewModel(
            accounts: [ResolvedAccount(account: account, provider: provider)],
            layoutStore: InMemoryHomeLayoutStore(),
            currentVisibility: { visibility },
            prepareVisibility: {
                preparations += 1
                if visibility.rowCustomization?.resolvedDefaults == nil {
                    visibility.rowCustomization?.resolvedDefaults = .init(mode: .providerFallback)
                }
            }
        )
        await vm.loadIfNeeded(for: visibility)
        await vm.loadIfNeeded(for: visibility)
        XCTAssertEqual(preparations, 1)
        XCTAssertEqual(provider.librariesCallCount, 1)

        let intent = visibility.intent
        visibility.rowCustomization?.resolvedDefaults = .init(mode: .combined)
        XCTAssertEqual(visibility.intent, intent)
        await vm.loadIfNeeded(for: visibility)
        XCTAssertEqual(preparations, 2)
        XCTAssertEqual(provider.librariesCallCount, 2)
    }

    func testMergeFlipTriggersReload() async {
        var merge = true
        let provider = FakeMediaProvider(allItems: [])
        let server = MediaServer(id: "srv", name: "Home", baseURL: URL(string: "http://host")!, provider: .jellyfin)
        let account = Account(id: "a", server: server, userID: "u", userName: "Me", deviceID: "d")
        let resolved = ResolvedAccount(account: account, provider: provider)
        let vm = HomeViewModel(
            accounts: [resolved],
            layoutStore: InMemoryHomeLayoutStore(),
            currentVisibility: { HomeLibraryVisibility(mergeLibrariesOnHome: merge) }
        )

        await vm.loadIfNeeded(for: HomeLibraryVisibility(mergeLibrariesOnHome: true))
        XCTAssertEqual(provider.librariesCallCount, 1)

        merge = false
        await vm.loadIfNeeded(for: HomeLibraryVisibility(mergeLibrariesOnHome: false))
        XCTAssertEqual(provider.librariesCallCount, 2)
    }
}
