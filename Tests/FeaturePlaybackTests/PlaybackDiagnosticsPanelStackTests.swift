#if canImport(SwiftUI)
import CoreModels
import SwiftUI
import XCTest
@testable import FeaturePlayback

/// Apple TV 4K has a 1 MB main-thread stack. The panel's inline size is a proxy for stack use,
/// which also depends on generated code and call depth.
@MainActor
final class PlaybackDiagnosticsPanelStackTests: XCTestCase {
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
