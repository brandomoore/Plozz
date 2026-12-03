#if canImport(SwiftUI)
import CoreModels
import SwiftUI
import XCTest
@testable import FeaturePlayback

/// The television Playback Info panel has to stay a small value (#524).
///
/// With every row of every section inline, the panel was a 23 KB value, and
/// building it overflowed the 1 MB main-thread stack of an Apple TV 4K
/// (tvOS 26.6): switching Playback Info on closed the app. This checks the
/// value's inline size, which catches that shape without a device. It is a
/// proxy: the stack the panel needs also depends on the generated code and on
/// how deep the caller already is.
@MainActor
final class PlaybackDiagnosticsPanelStackTests: XCTestCase {
    /// About half of the 23 KB the panel was when it overflowed.
    private static let panelValueByteLimit = 12_288

    func testTelevisionPanelStaysASmallValue() {
        let overlay = PlaybackDiagnosticsOverlay(diagnostics: PlaybackDiagnostics())
        let bytes = MemoryLayout.size(ofValue: overlay.televisionPanel(width: 1280))
        XCTAssertLessThanOrEqual(
            bytes, Self.panelValueByteLimit,
            "The television panel's inline size is \(bytes) bytes. See #524: box only a section that always draws exactly one view."
        )
    }
}
#endif
