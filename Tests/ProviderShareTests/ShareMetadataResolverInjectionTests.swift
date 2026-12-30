import Foundation
import XCTest

final class ShareMetadataResolverInjectionTests: XCTestCase {
    /// Locates a `Sources/ProviderShare/<file>` for reading, navigating up from this
    /// test file's compile-time path (…/Tests/ProviderShareTests/<this>).
    private func providerShareSource(_ file: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let repoRoot = testFile
            .deletingLastPathComponent() // ProviderShareTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
        let source = repoRoot
            .appendingPathComponent("Sources/ProviderShare")
            .appendingPathComponent(file)
        return try String(contentsOf: source, encoding: .utf8)
    }

    func testCoordinatorSourceNamesNoConcreteMetadataSelection() throws {
        let source = try providerShareSource("ShareCatalogCoordinator.swift")
        for forbidden in [
            "TVDBConfig.resolved()",
            "TVDBShareResolver(",
            "KeylessShareResolver(",
            "ArtworkRouter.shared",
            "OverviewRouter.shared",
            "ShareExternalResolverSelection"
        ] {
            XCTAssertFalse(
                source.contains(forbidden),
                "ShareCatalogCoordinator must not reference \(forbidden)"
            )
        }
    }

    func testResolverSourceReachesNoGlobalRouterOrClient() throws {
        let source = try providerShareSource("ShareMetadataResolver.swift")
        for forbidden in [
            "ArtworkRouter.shared",
            "OverviewRouter.shared",
            "KeylessIDResolver(",
            "TVDBClient("
        ] {
            XCTAssertFalse(
                source.contains(forbidden),
                "ShareMetadataResolver must not reference \(forbidden)"
            )
        }
    }
}
