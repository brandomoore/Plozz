import CoreGraphics
import CoreModels
import XCTest
@testable import FeatureLiveTVCore

@MainActor
final class LiveTVGuideWallpaperModelTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "LiveTVGuideWallpaperModelTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    private func makeModel(_ choice: LiveTVGuideWallpaperChoice = .rotate, defaults: UserDefaults? = nil) throws -> LiveTVGuideWallpaperModel {
        LiveTVGuideWallpaperModel(choice: choice, defaults: try defaults ?? makeDefaults(), render: Self.pixel)
    }

    /// One pixel, so the tests are about when a picture shows, not what is on it.
    private nonisolated static let pixel: LiveTVGuideWallpaperModel.Render = { _, _ in
        CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
    }

    private func open(_ model: LiveTVGuideWallpaperModel) { model.guideChanged(isOpen: true, isVisible: true, tone: .black) }
    private func close(_ model: LiveTVGuideWallpaperModel) { model.guideChanged(isOpen: false, isVisible: false, tone: .black) }

    func testEachOpeningShowsTheNextWallpaperAtOnce() async throws {
        let model = try makeModel()
        var seen: [LiveTVGuideWallpaper?] = []
        for _ in 0..<7 {
            open(model)
            seen.append(model.shown)
            if seen.count > 1 { XCTAssertNotNil(model.picture, "the next picture was made before the guide opened") }
            await model.finishPreparing()
            close(model)
        }
        XCTAssertEqual(seen, [.horizon, .aurora, .tide, .lagoon, .twilight, .mist, .horizon])
    }

    func testWallpaperStaysWhileTheGuideIsOpen() async throws {
        let model = try makeModel()
        open(model)
        await model.finishPreparing()
        // Search, or a channel started and stopped, hides and shows the picture without leaving the guide.
        for _ in 0..<3 {
            model.guideChanged(isOpen: true, isVisible: false, tone: .black)
            open(model)
        }
        XCTAssertEqual(model.shown, .horizon)
    }

    func testOpeningOverAPlayingChannelUsesNoTurn() async throws {
        let model = try makeModel()
        open(model)
        await model.finishPreparing()
        close(model)
        model.guideChanged(isOpen: true, isVisible: false, tone: .black)
        close(model)
        open(model)
        XCTAssertEqual(model.shown, .aurora)
    }

    func testReopeningBeforeTheNextIsMadeKeepsThePicture() async throws {
        let model = try makeModel()
        open(model)
        close(model)
        open(model)
        await model.finishPreparing()
        XCTAssertEqual(model.shown, .horizon)
        XCTAssertNotNil(model.picture)
    }

    func testChangingTheThemeRemakesThePictureWithoutTakingATurn() async throws {
        let model = try makeModel()
        open(model)
        await model.finishPreparing()
        let black = model.picture
        model.guideChanged(isOpen: true, isVisible: true, tone: .dark)
        await model.finishPreparing()
        XCTAssertEqual(model.shown, .horizon)
        XCTAssertNotNil(model.picture)
        XCTAssertFalse(model.picture === black)
    }

    func testRotationContinuesAfterRelaunch() async throws {
        let defaults = try makeDefaults()
        let first = try makeModel(defaults: defaults)
        open(first)
        await first.finishPreparing()
        let relaunched = try makeModel(defaults: defaults)
        open(relaunched)
        XCTAssertEqual(relaunched.shown, .aurora)
        await relaunched.finishPreparing()
    }

    func testAChosenWallpaperIsTheOnlyOneShown() async throws {
        let model = try makeModel()
        open(model)
        await model.finishPreparing()
        close(model)
        model.choose(.always(.mist))
        await model.finishPreparing()
        for _ in 0..<3 {
            open(model)
            XCTAssertEqual(model.shown, .mist)
            XCTAssertNotNil(model.picture)
            close(model)
        }
    }
}
