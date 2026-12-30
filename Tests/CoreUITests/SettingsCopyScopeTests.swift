import XCTest
@testable import CoreUI

final class SettingsCopyScopeTests: XCTestCase {

    func testDiagnosticsCopyDisclosesProcessorAndTechnicalActivity() {
        let automatic = resolve(SettingsCopy.automaticDiagnostics)
        XCTAssertTrue(automatic.contains("Sentry"), automatic)
        XCTAssertTrue(automatic.contains("screen categories"), automatic)
        XCTAssertTrue(automatic.contains("performance"), automatic)
        XCTAssertTrue(automatic.contains("Automatically"), automatic)
        XCTAssertTrue(automatic.contains("crash reports"), automatic)
        XCTAssertEqual(resolve(SettingsCopy.shareDiagnostics), "Share Diagnostics")
        XCTAssertTrue(resolve(SettingsCopy.diagnosticSharingRequired).contains("Share Diagnostics"))
        XCTAssertFalse(automatic.localizedCaseInsensitiveContains("anonymous"), automatic)
    }

    func testManualDiagnosticsDisclosesRecordsAndUserWrittenMessage() {
        let manual = resolve(SettingsCopy.manualDiagnostics)
        XCTAssertTrue(manual.contains("Sentry"), manual)
        XCTAssertTrue(manual.contains("playback and connection"), manual)
        XCTAssertTrue(manual.contains("search"), manual)
        XCTAssertTrue(manual.contains("your message"), manual)
        XCTAssertFalse(manual.contains("optional"), manual)
        XCTAssertEqual(resolve(SettingsCopy.diagnosticsMessage), "Message (required)")
        XCTAssertFalse(manual.localizedCaseInsensitiveContains("anonymous"), manual)
    }

    private func resolve(_ resource: LocalizedStringResource) -> String {
        String(localized: resource)
    }

    // MARK: Reach clause selection

    func testProfileScopeSaysAllYourDevicesWhenSyncing() {
        let copy = resolve(SettingsCopy.profileScope(syncEnabled: true, deviceName: "Apple TV"))
        XCTAssertTrue(copy.contains("all your devices"), copy)
        XCTAssertFalse(copy.contains("Apple TV"), copy)
    }

    func testProfileScopeNamesTheDeviceWhenNotSyncing() {
        let copy = resolve(SettingsCopy.profileScope(syncEnabled: false, deviceName: "Apple TV"))
        XCTAssertTrue(copy.contains("this Apple TV"), copy)
        XCTAssertFalse(copy.contains("all your devices"), copy)
    }

    func testEveryoneScopeSaysAllYourDevicesWhenSyncing() {
        let copy = resolve(SettingsCopy.everyoneScope(syncEnabled: true, deviceName: "iPhone"))
        XCTAssertTrue(copy.contains("every profile"), copy)
        XCTAssertTrue(copy.contains("all your devices"), copy)
    }

    func testEveryoneScopeNamesTheDeviceWhenNotSyncing() {
        let copy = resolve(SettingsCopy.everyoneScope(syncEnabled: false, deviceName: "iPhone"))
        XCTAssertTrue(copy.contains("every profile"), copy)
        XCTAssertTrue(copy.contains("this iPhone"), copy)
    }

    func testDeviceNameIsInterpolatedNotHardcoded() {
        let tv = resolve(SettingsCopy.everyoneScope(syncEnabled: false, deviceName: "Apple TV"))
        let pad = resolve(SettingsCopy.everyoneScope(syncEnabled: false, deviceName: "iPad"))
        XCTAssertTrue(tv.contains("Apple TV"), tv)
        XCTAssertTrue(pad.contains("iPad"), pad)
        XCTAssertNotEqual(tv, pad)
    }

    // MARK: Headings

    func testEveryoneHeadingAvoidsTakenVocabulary() {
        let heading = resolve(SettingsCopy.everyone)
        for taken in ["Household", "Family", "Home", "Shared"] {
            XCTAssertFalse(heading.contains(taken), "'\(taken)' is claimed by another product or by our own UI")
        }
    }

    func testEveryoneHeadingDoesNotNameTheHardware() {
        let heading = resolve(SettingsCopy.everyone)
        XCTAssertFalse(heading.contains("Apple TV"), heading)
        XCTAssertFalse(heading.contains("iPhone"), heading)
        XCTAssertFalse(heading.contains("Device"), heading)
    }
}
