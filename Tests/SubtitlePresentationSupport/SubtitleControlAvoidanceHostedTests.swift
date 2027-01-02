import CoreModels
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest
@testable import CoreUI
@testable import FeaturePlayback

@MainActor
final class SubtitleControlAvoidanceHostedTests: XCTestCase {
    #if os(iOS)
    func testTransparentDeviceStylePaintsEveryLineOfEnlargedSRTCue() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let lines = ["First caption", "Middle caption", "Final caption"]
        let cues = SubtitleCueParser.parseCues("1\n00:00:00,000 --> 00:01:00,000\n" + lines.joined(separator: "\n"))
        let cue = try XCTUnwrap(cues.first)
        for scale in [1.0, 1.5] {
            var appearance = SystemCaptionAppearance.current()
            appearance.relativeSize = scale
            appearance.background = .clear
            appearance.windowColor = .clear
            appearance.textColor = .init(red: 1, green: 1, blue: 1, alpha: 1)
            let style = appearance.applied(to: .profileDefault)
            let host = UIHostingController(rootView: SubtitleOverlayView(primary: [cue], style: style)
                .background(.black).ignoresSafeArea())
            window.rootViewController = host
            window.makeKeyAndVisible()
            try await waitUntil { !self.frames(in: host.view, relativeTo: window).isEmpty }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Three-line device caption at \(scale)x"
            attachment.lifetime = .keepAlways
            add(attachment)
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            for line in lines { XCTAssertTrue(text.contains(line), "At scale \(scale) only saw: \(text)") }
        }
    }

    func testMobileAvoidanceSwitchEditsTextAndBitmapStyles() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let controls = PlayerControlsModel()
        var saved = SubtitleStyle.profileDefault
        controls.subtitleStyle = saved
        let context = SubtitleStyleEditingContext(
            controls: controls, style: Binding(get: { saved }, set: { saved = $0 }),
            secondaryPreview: .constant(false)
        )
        let host = UIHostingController(rootView: NavigationStack {
            MobileSubtitleStyleEditor(viewModel: context)
        }.environment(\.locale, Locale(identifier: "en_US")))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1280, height: 900)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
        func listedSwitches(_ view: UIView) -> [UISwitch] {
            if let list = view as? UICollectionView {
                return list.visibleCells.flatMap { descendants($0).compactMap { $0 as? UISwitch } }
            }
            return view.subviews.flatMap(listedSwitches)
        }
        func toggle() -> UISwitch? {
            listedSwitches(host.view).max {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
        }
        for format: String? in [nil, "PGS"] {
            controls.secondarySubtitleImagePrimaryFormat = format
            context.applySubtitleStyle(.profileDefault)
            try await waitUntil {
                window.layoutIfNeeded()
                return listedSwitches(host.view).count == (format == nil ? 2 : 1) && toggle()?.isOn == true
            }
            let control = try XCTUnwrap(toggle())
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "Subtitle avoidance switch \(format ?? "text")"
            attachment.lifetime = .keepAlways
            add(attachment)
            control.setOn(false, animated: false)
            control.sendActions(for: .valueChanged)
            try await waitUntil { !saved.avoidsPlayerControls }
            XCTAssertFalse(controls.subtitleStyle.avoidsPlayerControls)
            XCTAssertTrue(saved.followsSystemStyle)
        }
    }
    #endif

    func testControlAvoidanceEditorDoesNotDisableDeviceCaptionMatching() {
        let controls = PlayerControlsModel()
        var saved = SubtitleStyle.profileDefault
        controls.subtitleStyle = saved
        let context = SubtitleStyleEditingContext(
            controls: controls, style: Binding(get: { saved }, set: { saved = $0 }),
            secondaryPreview: .constant(false)
        )
        var expected = saved
        expected.avoidsPlayerControls = false
        context.editSubtitleStyle { $0.avoidsPlayerControls = false }
        XCTAssertEqual(saved, expected)
        XCTAssertEqual(controls.subtitleStyle, expected)
        XCTAssertTrue(context.effectiveStyle.followsSystemStyle)
        XCTAssertFalse(context.effectiveStyle.avoidsPlayerControls)
        context.editSubtitleStyle { $0.avoidsPlayerControls = true }
        XCTAssertEqual(saved, .profileDefault)
    }

    func testRenderedTopArtworkStaysFixedWhileOnlyBottomArtworkAvoidsControls() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        root.view.backgroundColor = .black
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func bitmap(_ color: UIColor) throws -> CGImage {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 12)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 30, height: 12))
            }
            return try XCTUnwrap(image.cgImage)
        }
        let model = LiveSubtitleModel()
        model.style.followsSystemStyle = false
        model.style.opacity = 1
        model.beginLiveFeed()
        model.updateLiveCues([
            .init(id: 1, start: 0, end: 60, body: .image(.init(
                cgImage: try bitmap(.red), normalizedRect: CGRect(x: 0.2, y: 0.06, width: 0.6, height: 0.08),
                controlAvoidance: .fixed
            ))),
            .init(id: 2, start: 0, end: 60, body: .image(.init(
                cgImage: try bitmap(.green), normalizedRect: CGRect(x: 0.2, y: 0.86, width: 0.6, height: 0.08),
                controlAvoidance: .lowerRegion(
                    envelope: CGRect(x: 0.2, y: 0.84, width: 0.6, height: 0.12), minimumY: 0.18
                )
            )))
        ])
        model.tick(1)
        let controls = PlayerControlsModel()
        let fixture = ControlsFixture()
        fixture.height = root.view.bounds.height * 0.25
        let captions = UIHostingController(rootView: LiveSubtitleOverlay(model: model, controls: controls))
        let chrome = UIHostingController(rootView: FixtureControls(model: fixture, layout: controls.subtitleLayout))
        captions.safeAreaRegions = []
        chrome.safeAreaRegions = []
        for host in [captions as UIViewController, chrome as UIViewController] {
            root.addChild(host)
            host.view.backgroundColor = .clear
            host.view.frame = root.view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
        }
        var resting = (top: CGRect.null, bottom: CGRect.null)
        try await waitUntil {
            window.layoutIfNeeded()
            resting = self.coloredRegions(in: window)
            return !resting.top.isNull && !resting.bottom.isNull
        }
        fixture.visible = true
        var raised = resting
        try await waitUntil {
            window.layoutIfNeeded()
            raised = self.coloredRegions(in: window)
            return !raised.bottom.isNull && raised.bottom.minY < resting.bottom.minY - 10
        }
        XCTAssertEqual(raised.top, resting.top)
        XCTAssertEqual(raised.bottom.height, resting.bottom.height, accuracy: window.bounds.width / 480,
                       "Allow one row of quantization in the downsampled pixel capture")
        XCTAssertLessThanOrEqual(raised.bottom.maxY, try XCTUnwrap(controls.subtitleLayout.frame).minY)
        model.style.avoidsPlayerControls = false
        try await waitUntil {
            window.layoutIfNeeded()
            let disabled = self.coloredRegions(in: captions.view)
            return disabled.top == resting.top && disabled.bottom == resting.bottom
        }
        XCTAssertNotNil(controls.subtitleLayout.frame)
        model.style.avoidsPlayerControls = true
        try await waitUntil {
            window.layoutIfNeeded()
            return self.coloredRegions(in: window).bottom == raised.bottom
        }
        fixture.visible = false
        try await waitUntil {
            window.layoutIfNeeded()
            let restored = self.coloredRegions(in: window)
            return restored.top == resting.top && restored.bottom == resting.bottom
        }
    }

    func testDisplayClockReleasesItsDisplayLinkAndDoesNotOwnThePlayer() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        var engine: NativeVideoEngine? = NativeVideoEngine()
        var model: LiveSubtitleModel? = LiveSubtitleModel()
        var clock: SubtitleDisplayClockView? = SubtitleDisplayClockView()
        weak var weakEngine = engine
        weak var weakModel = model
        weak var weakClock = clock
        clock?.engine = engine
        clock?.subtitles = model
        window.rootViewController?.view.addSubview(try XCTUnwrap(clock))
        engine = nil
        model = nil
        XCTAssertNil(weakEngine)
        XCTAssertNil(weakModel)
        clock?.removeFromSuperview()
        clock = nil
        try await waitUntil { weakClock == nil }
    }

    func testHDRDialogueRetainsFixedTransparentSurfaceAcrossLinesAndGaps() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let model = LiveSubtitleModel()
        let controls = PlayerControlsModel()
        model.style.followsSystemStyle = false
        model.style.fontFamily = .system
        model.style.verticalPosition = 0.02
        model.style.verticalAnchor = .bottom
        model.style.positionReference = .screen
        model.style.hdrLuminanceScale = 0.5
        model.style.textColor = .init(red: 0, green: 1, blue: 0, alpha: 1)
        model.style.opacity = 1
        model.isHDR = true
        let video = window.bounds.insetBy(dx: 0, dy: max(105, window.bounds.height * 0.13))
        model.videoRect = video
        model.beginLiveFeed()
        model.updateLiveCues([
            .init(id: 1, start: 0, end: 2, body: .text(.init("First line"))),
            .init(id: 2, start: 3, end: 8, body: .text(.init("Second line\ncontinues here")))
        ])
        let host = UIHostingController(rootView: LiveSubtitleOverlay(
            model: model, controls: controls, scheduledArtwork: ScheduledASSArtworkView()
        ))
        host.safeAreaRegions = []
        host.view.backgroundColor = .red
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func textSurface(_ v: UIView) -> SubtitleLineView? {
            if let line = v as? SubtitleLineView { return line }
            return v.subviews.lazy.compactMap { textSurface($0) }.first
        }
        func regions() -> (top: CGRect, bottom: CGRect) {
            self.coloredRegions(in: window, greenThreshold: 90)
        }
        let pixel = window.bounds.width / 480
        model.tick(1)
        var first = CGRect.null
        try await waitUntil {
            let rendered = regions()
            first = rendered.bottom
            return !first.isNull && first.minY > video.maxY && abs(rendered.top.maxY - window.bounds.maxY) <= pixel
        }
        let line = try XCTUnwrap(textSurface(host.view))
        let surface = line.convert(line.bounds, to: window)
        XCTAssertTrue(!line.isOpaque && surface.width == window.bounds.width)
        XCTAssertEqual(surface.minY, video.maxY, accuracy: 1)
        model.tick(2.5)
        try await waitUntil {
            let rendered = regions()
            return rendered.bottom.isNull && abs(rendered.top.maxY - window.bounds.maxY) <= pixel
                && textSurface(host.view) === line && line.convert(line.bounds, to: window) == surface
        }
        model.tick(4)
        var second = CGRect.null
        try await waitUntil {
            second = regions().bottom
            return second.minY > video.maxY && second.height > first.height * 1.5 && !second.isNull
        }
        XCTAssertTrue(textSurface(host.view) === line)
        XCTAssertTrue(line.convert(line.bounds, to: window) == surface)
        XCTAssertEqual(second.maxY, first.maxY, accuracy: pixel)
        model.tick(1)
        try await waitUntil { regions().bottom == first && textSurface(host.view) === line }
        model.tick(4)
        try await waitUntil { regions().bottom == second && textSurface(host.view) === line }
        controls.subtitleLayout.frame = CGRect(x: 0, y: video.maxY - 120, width: window.bounds.width, height: 260)
        try await waitUntil {
            let raised = regions().bottom
            return !raised.isNull && raised.maxY < video.maxY - 120
        }
        controls.subtitleLayout.frame = nil
        try await waitUntil { regions().bottom == second }
        model.videoRect = window.bounds.insetBy(dx: 0, dy: 5)
        try await waitUntil {
            let rendered = regions()
            return rendered.bottom == second && abs(rendered.top.maxY - window.bounds.maxY) <= pixel
                && (textSurface(host.view)?.bounds.width ?? window.bounds.width) < window.bounds.width
        }
    }

    func testHeldDialogueTracksPictureBottomWithoutFollowingChangingSideBars() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let model = LiveSubtitleModel()
        model.style.followsSystemStyle = false
        model.style.fontFamily = .system
        model.style.positionReference = .picture
        model.style.verticalAnchor = .bottom
        model.style.verticalPosition = 0
        model.style.horizontalOffset = 0.2
        let video = window.bounds.insetBy(dx: 0, dy: window.bounds.height * 0.1)
        model.videoRect = video
        model.loadPrimary(SubtitleCueParser.parse("WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nHeld dialogue.\n", id: 1))
        model.tick(1)
        let host = UIHostingController(rootView: LiveSubtitleOverlay(model: model, controls: PlayerControlsModel()))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for (dx, dy) in [(0.0, 0.0), (15.0, 12.0), (-15.0, 24.0)] {
            let active = video.insetBy(dx: 20, dy: dy).offsetBy(dx: dx, dy: 0)
            model.activePictureRect = active
            try await waitUntil {
                window.layoutIfNeeded()
                guard let frame = self.frames(in: host.view, relativeTo: window).first else { return false }
                return abs(frame.maxY - active.maxY) <= 1
            }
            let frame = try XCTUnwrap(frames(in: host.view, relativeTo: window).first)
            XCTAssertEqual(frame.midX, video.midX + 0.05 * video.width, accuracy: 1)
        }
    }

    func testSeparateControlsHostLiftsAndRestoresRenderedSubtitlesWithoutChangingSavedStyle() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let model = LiveSubtitleModel()
        model.style.fontFamily = .system
        model.style.verticalPosition = 0.06
        model.style.followsSystemStyle = false
        let originalStyle = model.style
        model.loadPrimary(SubtitleCueParser.parse("WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nA visible subtitle gyp.\n", id: 1))
        model.tick(1)
        let controls = PlayerControlsModel()
        let fixture = ControlsFixture()
        let root = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let captions = UIHostingController(rootView: LiveSubtitleOverlay(model: model, controls: controls))
        let chrome = UIHostingController(rootView: FixtureControls(model: fixture, layout: controls.subtitleLayout))
        for host in [captions as UIViewController, chrome as UIViewController] {
            root.addChild(host)
            host.view.backgroundColor = .clear
            host.view.frame = root.view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
        }
        captions.safeAreaRegions = []
        chrome.safeAreaRegions = []
        try await waitUntil {
            window.layoutIfNeeded()
            return !self.frames(in: captions.view, relativeTo: window).isEmpty
        }
        let resting = try XCTUnwrap(frames(in: captions.view, relativeTo: window).first)
        #if DEBUG
        let line = try XCTUnwrap(subtitleLines(in: captions.view).first)
        let builds = line.layoutBuildCountForTesting
        #endif
        fixture.visible = true
        try await waitUntil {
            window.layoutIfNeeded()
            guard let obstruction = controls.subtitleLayout.frame,
                  let frame = self.frames(in: captions.view, relativeTo: window).first else { return false }
            return abs(frame.maxY - (obstruction.minY - SubtitleOverlayGeometry.controlsClearance)) <= 1
        }
        let raised = try XCTUnwrap(frames(in: captions.view, relativeTo: window).first)
        XCTAssertLessThan(raised.maxY, resting.maxY)
        XCTAssertEqual(raised.size, resting.size)
        XCTAssertEqual(model.style, originalStyle)

        fixture.height = 220
        try await waitUntil {
            window.layoutIfNeeded()
            guard let obstruction = controls.subtitleLayout.frame,
                  let frame = self.frames(in: captions.view, relativeTo: window).first else { return false }
            return abs(frame.maxY - (obstruction.minY - SubtitleOverlayGeometry.controlsClearance)) <= 1
                && frame.maxY < raised.maxY
        }
        fixture.visible = false
        try await waitUntil {
            window.layoutIfNeeded()
            guard let frame = self.frames(in: captions.view, relativeTo: window).first else { return false }
            return controls.subtitleLayout.frame == nil && abs(frame.maxY - resting.maxY) <= 1
        }
        XCTAssertEqual(model.style, originalStyle)
        #if DEBUG
        XCTAssertEqual(line.layoutBuildCountForTesting, builds, "Moving around controls must reuse shaped text")
        #endif
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }

        let attachment = XCTAttachment(image: image)
        attachment.name = "Restored subtitle position after controls hide"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func subtitleLines(in view: UIView) -> [SubtitleLineView] {
        if let line = view as? SubtitleLineView { return [line] }
        return view.subviews.flatMap { subtitleLines(in: $0) }
    }

    #if os(tvOS)
    func testUpNextKeepsDialogueAtOneHeightUntilDismissedAndHonorsAvoidance() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let subtitles = LiveSubtitleModel()
        subtitles.style.followsSystemStyle = false
        subtitles.style.verticalPosition = 0.08
        subtitles.loadPrimary(SubtitleCueParser.parse("""
        1
        00:00:00,000 --> 00:00:03,000
        We should stay here until the end of the credits.

        2
        00:00:03,000 --> 00:00:06,000
        Yes.
        """))
        subtitles.tick(1)
        let model = PlayerControlsModel()
        model.upNextCard.info = UpNextInfo(
            item: .init(id: "next", title: "Next", kind: .episode, allowsTitleBasedMetadataMatching: false),
            showName: Text("Next"), metaLine: nil, thumbnailURLs: [], blurThumbnail: false
        )
        let host = UIHostingController(rootView: ZStack {
            LiveSubtitleOverlay(model: subtitles, controls: model)
            UpNextCardView(model: model, palette: .dark, onPlayNext: {}, onDismiss: { _ in }, onPlayPause: {})
        }.transaction { $0.disablesAnimations = true })
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func caption() -> CGRect? {
            window.layoutIfNeeded()
            return frames(in: host.view, relativeTo: window).first
        }
        try await waitUntil { caption() != nil }
        let original = try XCTUnwrap(caption())
        model.upNextCard.presentation = .passive
        try await waitUntil {
            guard let card = model.subtitleLayout.frame(for: .card), let line = caption() else { return false }
            return original.intersects(card) && line.maxY <= card.minY - SubtitleOverlayGeometry.controlsClearance + 1
        }
        let raised = try XCTUnwrap(caption())
        subtitles.tick(4)
        try await waitUntil { (caption()?.width ?? .infinity) < raised.width / 2 }
        XCTAssertEqual(try XCTUnwrap(caption()).maxY, raised.maxY, accuracy: 1)
        subtitles.style.avoidsPlayerControls = false
        try await waitUntil { abs((caption()?.maxY ?? 0) - original.maxY) < 1 }
        subtitles.style.avoidsPlayerControls = true
        model.upNextCard.presentation = .focused
        try await waitUntil { (caption()?.maxY ?? .infinity) <= raised.maxY + 1 }
        model.upNextCard.presentation = .hidden
        try await waitUntil { model.subtitleLayout.frames.isEmpty && abs((caption()?.maxY ?? 0) - original.maxY) < 1 }
    }

    func testShortTitleTransportKeepsCenteredCaptionsAboveTheWholeControlBand() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let subtitles = LiveSubtitleModel()
        subtitles.style.fontFamily = .system
        subtitles.style.followsSystemStyle = false
        subtitles.style.verticalPosition = 0.06
        subtitles.loadPrimary(SubtitleCueParser.parse(
            "WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nA centered caption.\n", id: 1
        ))
        subtitles.tick(1)
        let model = PlayerControlsModel()
        model.title = "Ted Lasso"
        model.subtitle = "S1, E4 · For the Children"
        model.controlsVisible = true
        host.rootView = AnyView(ZStack {
            LiveSubtitleOverlay(model: subtitles, controls: model)
            PlayerControls(model: model, palette: .dark, actions: PlayerOptionsActions(), onExitToSurface: {})
        }.transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        })
        try await waitUntil {
            window.layoutIfNeeded()
            return model.subtitleLayout.frame(for: .title) != nil
                && !self.frames(in: host.view, relativeTo: window).isEmpty
        }
        for _ in 0..<2 {
            let title = try XCTUnwrap(model.subtitleLayout.frame(for: .title))
            let caption = try XCTUnwrap(frames(in: host.view, relativeTo: window).first)
            XCTAssertLessThanOrEqual(caption.maxY, title.minY - SubtitleOverlayGeometry.controlsClearance + 1,
                                     "A centered caption cannot remain in the empty gap beside the bottom tabs.")
            model.controlsVisible = false
            try await waitUntil { model.subtitleLayout.frames.isEmpty }
            model.controlsVisible = true
            try await waitUntil {
                window.layoutIfNeeded()
                return model.subtitleLayout.frame(for: .title) != nil
            }
        }
        var painted: UIImage?
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let image = try XCTUnwrap(DetailTransitionSnapshot.image(of: window))
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLevel = .accurate
            recognition.usesLanguageCorrection = false
            recognition.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([recognition])
            let text = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if text.contains("Ted Lasso"), text.contains("centered caption") { painted = image; break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        let attachment = XCTAttachment(image: try XCTUnwrap(painted, "Capture must paint the transport and caption together."))
        attachment.name = "Short-title transport subtitle clearance"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testSubtitleMenuKeepsTheNormalTitleClearanceWhenItsTitleFades() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            PlayerScreenshotHook.pendingPanel = nil
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let menu = try await captionPosition(with: .subtitleTracks, in: window, host: host)
        let normal = try await captionPosition(with: nil, in: window, host: host)
        XCTAssertEqual(menu.minY, normal.minY, accuracy: 1)
        XCTAssertEqual(menu.size, normal.size)
    }

    private func captionPosition(
        with panel: PlayerScreenshotHook.Panel?, in window: UIWindow, host: UIHostingController<AnyView>
    ) async throws -> CGRect {
        let subtitles = LiveSubtitleModel()
        subtitles.style.fontFamily = .system
        subtitles.style.followsSystemStyle = false
        subtitles.loadPrimary(SubtitleCueParser.parse("WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nStay here.\n", id: 1))
        subtitles.tick(1)
        let model = PlayerControlsModel()
        model.controlsVisible = true
        model.title = "A long title that reserves the normal subtitle clearance across the middle of the player"
        model.subtitleOptions = [
            .init(id: PlayerTrackOption.offID, title: Text("Off"), isSelected: false),
            .init(id: 1, title: Text("English"), isSelected: true)
        ]
        PlayerScreenshotHook.pendingPanel = panel
        host.rootView = AnyView(ZStack {
            LiveSubtitleOverlay(model: subtitles, controls: model)
            PlayerControls(model: model, palette: .dark, actions: PlayerOptionsActions(), onExitToSurface: {})
        }.transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        }.id(UUID()))
        try await waitUntil(
            failureMessage: "Subtitle menu layout did not settle: panelOpen=\(model.isPanelOpen), "
                + "pendingPanel=\(String(describing: PlayerScreenshotHook.pendingPanel)), "
                + "title=\(model.subtitleLayout.frame(for: .title) != nil), "
                + "menu=\(model.subtitleLayout.frame(for: .menu) != nil), "
                + "captions=\(self.frames(in: host.view, relativeTo: window).count)"
        ) {
            window.layoutIfNeeded()
            return model.subtitleLayout.frame(for: .title) != nil
                && !self.frames(in: host.view, relativeTo: window).isEmpty
                && (panel == nil || (model.isPanelOpen && model.subtitleLayout.frame(for: .menu) != nil))
        }
        let caption = try XCTUnwrap(frames(in: host.view, relativeTo: window).first)
        if panel != nil {
            let panelFrame = try XCTUnwrap(model.subtitleLayout.frame(for: .menu))
            XCTAssertFalse(caption.intersects(panelFrame), "This fixture compares an unobstructed caption")
        }
        return caption
    }

    func testInfoEntryKeepsCenteredCaptionsJustAboveTheVisibleCard() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let subtitles = LiveSubtitleModel()
        subtitles.style.fontFamily = .system
        subtitles.style.followsSystemStyle = false
        subtitles.style.verticalPosition = 0.06
        subtitles.loadPrimary(SubtitleCueParser.parse(
            "WEBVTT\n\n00:00:00.000 --> 00:01:00.000\nA centered caption.\n", id: 1
        ))
        subtitles.tick(1)
        let model = PlayerControlsModel()
        model.title = "Subtitle clearance fixture"
        model.infoCard.headline = "Info card fixture"
        model.infoCard.overview = "Visible card content with the title and scrubber still mounted but hidden above it."
        let root = UIViewController()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = root
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let captions = UIHostingController(rootView: LiveSubtitleOverlay(model: subtitles, controls: model))
        let chrome = UIHostingController(rootView: PlayerControls(
            model: model, palette: .dark, actions: PlayerOptionsActions(), onExitToSurface: {}
        ).transaction {
            $0.disablesAnimations = true
            $0.animation = nil
        })
        captions.safeAreaRegions = []
        chrome.safeAreaRegions = []
        for host in [captions as UIViewController, chrome as UIViewController] {
            root.addChild(host)
            host.view.backgroundColor = .clear
            host.view.frame = root.view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
        }
        try await waitUntil { !self.frames(in: captions.view, relativeTo: window).isEmpty }
        model.controlsVisible = true
        model.controlBar.entry = .info
        model.controlBarVisible = true
        try await waitUntil {
            window.layoutIfNeeded()
            guard let card = model.subtitleLayout.frame(for: .card),
                  let caption = self.frames(in: captions.view, relativeTo: window).first else { return false }
            return abs(caption.maxY - (card.minY - SubtitleOverlayGeometry.controlsClearance)) <= 1
        }
        XCTAssertNil(model.subtitleLayout.frame(for: .title))
        XCTAssertNil(model.subtitleLayout.frame(for: .timeline))
        XCTAssertNil(model.subtitleLayout.frame(for: .trackControls))
        let card = try XCTUnwrap(model.subtitleLayout.frame(for: .card))
        let caption = try XCTUnwrap(frames(in: captions.view, relativeTo: window).first)
        XCTAssertEqual(caption.maxY, card.minY - SubtitleOverlayGeometry.controlsClearance, accuracy: 1)
        let info = try XCTUnwrap(model.subtitleLayout.frame(for: .tab("info")))
        XCTAssertFalse(caption.intersects(info))
        var paintedCard: UIImage?
        let paintDeadline = ContinuousClock.now + .seconds(5)
        repeat {
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let recognition = VNRecognizeTextRequest()
            recognition.recognitionLevel = .accurate
            recognition.usesLanguageCorrection = false
            recognition.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage), options: [:]).perform([recognition])
            let words = (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if words.localizedCaseInsensitiveContains("Info card fixture") {
                paintedCard = image
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < paintDeadline
        let image = try XCTUnwrap(paintedCard, "Capture must contain the actually painted Info card, not just its geometry")
        let attachment = XCTAttachment(image: image)
        attachment.name = "Caption clears the Info card, not invisible transport"
        attachment.lifetime = .keepAlways
        add(attachment)
        model.controlBarVisible = false
        model.controlsVisible = false
        try await waitUntil { model.subtitleLayout.frames.isEmpty }
        XCTAssertEqual(subtitles.style.verticalPosition, 0.06)
    }

    func testRealTVTransportPublishesOnlyVisibleControlBounds() async throws {
        let scene = try await activeScene()
        let previous = scene.windows.first(where: \.isKeyWindow)
        let model = PlayerControlsModel()
        model.controlsVisible = true
        model.title = "Synthetic caption fixture"
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PlayerControls(
            model: model, palette: .dark, actions: PlayerOptionsActions(), onExitToSurface: {}
        ))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        try await waitUntil { model.subtitleLayout.frame != nil }
        let controls = try XCTUnwrap(model.subtitleLayout.frame)
        XCTAssertGreaterThan(controls.minY, window.bounds.midY, "Do not report the full-screen scrim as controls")
        XCTAssertLessThan(controls.minY, window.bounds.maxY)
        model.controlsVisible = false
        try await waitUntil { model.subtitleLayout.frame == nil }
        model.controlsVisible = true
        try await waitUntil { model.subtitleLayout.frame != nil }
    }
    #endif

    private func frames(in view: UIView, relativeTo window: UIWindow) -> [CGRect] {
        if let line = view as? SubtitleLineView { return [line.convert(line.bounds, to: window)] }
        return view.subviews.flatMap { frames(in: $0, relativeTo: window) }
    }

    private func coloredRegions(in view: UIView, greenThreshold: UInt8 = 220) -> (top: CGRect, bottom: CGRect) {
        let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
            _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        guard let image = image.cgImage else { return (.null, .null) }
        let width = 480
        let height = max(1, Int(CGFloat(width) * view.bounds.height / view.bounds.width))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { raw in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var red = CGRect.null, green = CGRect.null
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let point = CGRect(x: x, y: y, width: 1, height: 1)
                if bytes[offset] > 220 && bytes[offset + 1] < 40 { red = red.union(point) }
                if bytes[offset + 1] > greenThreshold && bytes[offset] < 40 { green = green.union(point) }
            }
        }
        let transform = CGAffineTransform(scaleX: view.bounds.width / CGFloat(width),
                                          y: view.bounds.height / CGFloat(height))
        return (red.applying(transform), green.applying(transform))
    }

    private func activeScene() async throws -> UIWindowScene {
        try await waitUntil {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
        return try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
    }

    private func waitUntil(
        failureMessage: @autoclosure () -> String = "Subtitle/control layout did not settle",
        _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), failureMessage())
    }
}

@MainActor @Observable
private final class ControlsFixture {
    var visible = false
    var height: CGFloat = 160
}

private struct FixtureControls: View {
    let model: ControlsFixture
    let layout: SubtitleControlsLayout
    var body: some View {
        VStack {
            Spacer(minLength: 0)
            Rectangle().fill(.black.opacity(0.8))
                .frame(height: model.height)
                .reportSubtitleControlsFrame(isVisible: model.visible) { layout.frame = $0 }
                .opacity(model.visible ? 1 : 0)
        }
        .ignoresSafeArea()
    }
}
