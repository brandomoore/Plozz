import XCTest
@testable import CoreModels

final class AppLanguageTests: XCTestCase {

    // MARK: Storage round-trip

    func testSystemRoundTripsThroughStorage() {
        XCTAssertEqual(AppLanguage(storageValue: AppLanguage.system.storageValue), .system)
        XCTAssertEqual(AppLanguage.system.storageValue, "")
    }

    func testExplicitRoundTripsThroughStorage() {
        let spanish = AppLanguage.explicit("es")
        XCTAssertEqual(AppLanguage(storageValue: spanish.storageValue), spanish)
    }

    func testUnsetStorageMeansSystem() {
        XCTAssertEqual(AppLanguage(storageValue: ""), .system)
    }

    // MARK: Locale construction

    func testSystemProducesNoLocaleOverride() {
        XCTAssertNil(AppLanguage.system.locale)
    }

    func testExplicitLanguageProducesMatchingLocale() {
        let locale = AppLanguage.explicit("es").locale
        XCTAssertEqual(locale?.language.languageCode?.identifier, "es")
    }

    func testExplicitLanguageKeepsDeviceRegion() throws {
        let region = try XCTUnwrap(Locale.current.region)
        let locale = try XCTUnwrap(AppLanguage.explicit("es").locale)
        XCTAssertEqual(locale.region, region)
    }

    // MARK: Available languages

    func testAvailableAlwaysOffersSystemFirst() {
        XCTAssertEqual(AppLanguage.available().first, .system)
    }

    func testAvailableOnlyIncludesShippedLocalizations() {
        let bundle = Bundle(for: type(of: self))
        let shipped = Set(bundle.localizations.filter { $0 != "Base" })

        for language in AppLanguage.available(in: bundle) {
            guard case let .explicit(code) = language else { continue }
            if code == "en" { continue }
            XCTAssertTrue(shipped.contains(code), "\(code) is offered but not shipped")
        }
    }

    func testDebugOffersEveryShippedLocalization() throws {
        #if !DEBUG
        throw XCTSkip("Release builds offer only releaseReady languages.")
        #else
        let bundle = Bundle(for: type(of: self))
        let shipped = Set(bundle.localizations).subtracting(["Base"])

        let offered = Set(AppLanguage.available(in: bundle).compactMap { language -> String? in
            guard case let .explicit(code) = language else { return nil }
            return code
        })
        XCTAssertEqual(offered, shipped.union(["en"]))
        #endif
    }

    func testInProgressReflectsReleaseReadyMembership() {
        XCTAssertFalse(AppLanguage.isInProgress("en"))
        for code in AppLanguage.releaseReady {
            XCTAssertFalse(AppLanguage.isInProgress(code))
        }
        XCTAssertTrue(AppLanguage.isInProgress("zz"))
    }

    func testEnglishIsExplicitlySelectableWithoutBeingAReleaseCatalogLanguage() {
        let bundle = Bundle(for: type(of: self))
        XCTAssertTrue(AppLanguage.available(in: bundle).contains(.explicit("en")))
        XCTAssertFalse(AppLanguage.releaseReady.contains("en"))
    }

    func testExplicitLanguageCarriesReadingDirection() {
        XCTAssertEqual(AppLanguage.explicit("ar").isRightToLeft, true)
        XCTAssertEqual(AppLanguage.explicit("he").isRightToLeft, true)
        XCTAssertEqual(AppLanguage.explicit("ur").isRightToLeft, true)
        XCTAssertEqual(AppLanguage.explicit("bn").isRightToLeft, false)
        XCTAssertEqual(AppLanguage.explicit("en").isRightToLeft, false)
        XCTAssertEqual(AppLanguage.explicit("zh-Hant").isRightToLeft, false)
        XCTAssertNil(AppLanguage.system.isRightToLeft)
    }

    func testAvailableExcludesBaseLocalization() {
        let offered = AppLanguage.available().map(\.storageValue)
        XCTAssertFalse(offered.contains("Base"))
    }

    // MARK: Display names

    func testExplicitLanguageUsesItsOwnEndonym() {
        XCTAssertEqual(AppLanguage.explicit("es").endonym, "Español")
        XCTAssertEqual(AppLanguage.explicit("de").endonym, "Deutsch")
    }

    func testSystemHasNoEndonymAndUsesACopyResource() {
        XCTAssertNil(AppLanguage.system.endonym)
        XCTAssertFalse(String(localized: AppLanguage.systemOptionTitle).isEmpty)
    }

    /// Locale.language.region selects localized resources, while Locale.region controls
    /// formatting.
    func testRegionalTagKeepsLanguageRegionButUsesDeviceFormatting() throws {
        let locale = try XCTUnwrap(AppLanguage.explicit("pt-BR").locale)
        XCTAssertEqual(locale.language.languageCode?.identifier, "pt")
        XCTAssertEqual(locale.language.region?.identifier, "BR",
                       "The language region selects the localization and must survive")
        XCTAssertEqual(locale.region, Locale.current.region,
                       "Formatting still follows the device")
    }

    func testOnlyReleaseReadyLanguagesAreOffered() {
        let offered = Set(AppLanguage.available().compactMap { language -> String? in
            guard case let .explicit(code) = language else { return nil }
            return code
        })
        XCTAssertTrue(offered.contains("en"))
        XCTAssertTrue(
            offered.subtracting(["en"])
                .isSubset(of: Set(AppLanguage.releaseReady))
        )
    }

    // MARK: Persistence

    func testStorePersistsAndReloadsSelection() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }

        let store = AppLanguageSettingsStore(defaults: defaults)
        XCTAssertEqual(store.load(), .system, "Defaults to following the device")

        store.save(.explicit("de"))
        XCTAssertEqual(AppLanguageSettingsStore(defaults: defaults).load(), .explicit("de"))
    }

    func testLanguageIsScopedPerProfile() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }

        let primary = AppLanguageSettingsStore(defaults: defaults)
        let guest = AppLanguageSettingsStore(defaults: defaults, namespace: "guest-profile")

        primary.save(.explicit("es"))
        guest.save(.explicit("de"))

        XCTAssertEqual(primary.load(), .explicit("es"))
        XCTAssertEqual(guest.load(), .explicit("de"))
    }
}
