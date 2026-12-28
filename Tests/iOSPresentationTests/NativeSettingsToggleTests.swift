#if os(iOS)
import CoreModels
@testable import CoreUI
import FeatureProfiles
import FeatureHomeCore
@testable import FeaturePlayback
@testable import FeatureSettings
import Observation
import SwiftUI
import UIKit
import Vision
import XCTest

@MainActor
final class NativeSettingsToggleTests: XCTestCase {
    func testHomeTrailersAndMusicUsesActiveProfilesThemeMusicModel() throws {
        let suite = "HomeThemeMusic-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ThemeMusicSettingsModel(store: ThemeMusicSettingsStore(defaults: defaults))
        let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
        background.settings.detailMode = .themeMusic
        let page = HeroSettingsScreen(page: .trailers, libraries: [], accounts: [])
            .environment(HeroSettingsModel(store: InMemoryHeroSettingsStore()))
            .environment(background)
            .themeMusicScope(
                controller: ThemeMusicController(), model: model, background: background.settings,
                isBlocked: true, authorization: .denied, authenticatedHTTPResolver: UnusedThemeResolver()
            )
        let host = UIHostingController(rootView: page)
        XCTAssertGreaterThan(host.sizeThatFits(in: CGSize(width: 390, height: 900)).height, 0)
    }

    private struct UnusedThemeResolver: AuthenticatedHTTPResourceResolving {
        func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL { throw AppError.notFound }
    }

    func testDetailHeroArtworkFillsTheInsetPreviewAndLeavesRoomBelowTheLastSlider() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 900)
        var cardBounds = CGRect.zero
        let card = SettingsPageList {
            SettingsSectionGroup {
                HeroLogoSizeControl(size: .constant(.default), textSize: .constant(.default), surface: .detail)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardBounds = $0 }
        }
        .frame(width: 390)
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .background(.black)
        window.rootViewController = UIHostingController(rootView: card)
        window.makeKeyAndVisible()
        try await settle(window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        add(XCTAttachment(image: image))
        let text = try XCTUnwrap(HeroTextInk.frames(in: image, terms: ["Text size"])["Text size"])
        XCTAssertGreaterThanOrEqual(cardBounds.maxY - text.maxY, MobileSettingsMetrics.rowInset)
        let inset = MobileSettingsMetrics.rowInset
        func isSky(_ x: CGFloat, _ y: CGFloat) throws -> Bool {
            let rgb = try pixel(image, CGPoint(x: x, y: y))
            return rgb[2] - rgb[0] > 25
        }
        XCTAssertFalse(try isSky(cardBounds.midX, cardBounds.minY + inset - 2))
        XCTAssertTrue(try isSky(cardBounds.midX, cardBounds.minY + inset + 2))
        for edge in [cardBounds.minX + inset, cardBounds.maxX - inset] {
            let inward: CGFloat = edge < cardBounds.midX ? 2 : -2
            XCTAssertTrue(try isSky(edge + inward, cardBounds.minY + inset + 24))
            XCTAssertFalse(try isSky(edge - inward, cardBounds.minY + inset + 24))
        }
    }

    func testRegularHeroPreviewAlignsVisibleWordmarkWithActionsAsLogoSizeChanges() throws {
        for size in [HeroLogoSize.default, try XCTUnwrap(HeroLogoSize.allSizes.last)] {
            let preview = HeroLogoSizePreview(size: size, surface: .detail, layout: .regular)
                .frame(width: 820, height: 360)
            let image = try XCTUnwrap(ImageRenderer(content: preview).cgImage)
            // Only the leading strip is needed; exclude the sun from the artwork.
            let strip = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 80, height: image.height)))
            var bytes = [UInt8](repeating: 0, count: strip.width * strip.height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: strip.width, height: strip.height, bitsPerComponent: 8,
                    bytesPerRow: strip.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                ))
                context.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
            }
            func leadingInk(in rows: Range<Int>) throws -> Int {
                try XCTUnwrap((0..<strip.width).first { x in
                    rows.contains { y in bytes[(y * strip.width + x) * 4] > 208 }
                })
            }
            let divide = strip.height * 2 / 3
            let logo = try leadingInk(in: 0..<divide)
            let action = try leadingInk(in: divide..<strip.height)
            XCTAssertLessThanOrEqual(abs(logo - action), 2, "Logo: \(logo), action: \(action), size: \(size)")
        }
    }

    func testVideoUpscalingShowsProfileSelectionOnPhoneAndTablet() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "VideoUpscalingMobile-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: defaults))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
            window.rootViewController = UIHostingController(rootView:
                List {
                    SettingsSectionGroup("Video") {
                        VideoUpscalingControl(selection: Binding(
                            get: { model.settings.videoUpscaling },
                            set: { model.settings.videoUpscaling = $0 }
                        ))
                    }
                    .connectedCard(first: true, last: false)
                }
                .settingsPageSurface()
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.colorScheme, .dark)
                .background(.black)
            )
            window.makeKeyAndVisible()
            for mode in [VideoUpscaling.automatic, .off, .standard, .animation] {
                model.settings.videoUpscaling = mode
                try await settle(window)
                let text = try captureText(window, name: "Video-upscaling-\(width)-\(mode.rawValue)")
                XCTAssertTrue(text.contains("Video upscaling"), text)
                XCTAssertTrue(text.contains(String(localized: mode.title)), text)
                XCTAssertEqual(text.contains("720p or below"), mode == .automatic, text)
            }
        }
    }

    func testSettingsGroupPadsWrappedTextWithoutChangingCompactOrSelfInsetRows() throws {
        func height(_ view: some View, width: CGFloat, size: DynamicTypeSize) -> CGFloat {
            UIHostingController(rootView: view.environment(\.dynamicTypeSize, size))
                .sizeThatFits(in: CGSize(width: width, height: 1_000)).height
        }
        let message = Text(verbatim: "Couldn’t reach the service. Check your internet connection and try again.")
            .plozzForeground(.secondary)
        for (width, size) in [(CGFloat(350), DynamicTypeSize.large), (CGFloat(700), .accessibility2)] {
            let text = height(message, width: width - 32, size: size)
            let wrapped = height(SettingsSectionGroup { message }, width: width, size: size)
            XCTAssertEqual(wrapped - text, 24, accuracy: 1)
            let action = SettingsSectionGroup {
                Button {} label: { message }.settingsActionRow()
            }
            XCTAssertEqual(height(action, width: width, size: size) - text, 32, accuracy: 1)
            let source = HomeEditorRowLabel(
                title: Text(verbatim: "Movies"), subtitle: Text(verbatim: "Server"), subtitleProvider: .plex
            )
            let choice = SettingsSectionGroup {
                Button {} label: { source }.settingsActionRow()
            }
            let contentHeight = height(source, width: width - 32, size: size)
            XCTAssertEqual(height(choice, width: width, size: size) - contentHeight, 32, accuracy: 1)
            for label in [
                HomeEditorRowLabel(title: Text(verbatim: "Movies")),
                HomeEditorRowLabel(title: Text(verbatim: "Movies"), accessory: nil, selectionNumber: 1)
            ] {
                let row = SettingsSectionGroup {
                    Button {} label: { label }.settingsActionRow()
                }
                let labelHeight = height(label, width: width - 32, size: size)
                XCTAssertEqual(height(row, width: width, size: size) - labelHeight, 20, accuracy: 1)
            }
            let custom = height(SettingsSectionGroup {
                message.settingsRowInsets(horizontal: 16, vertical: 16)
            }, width: width, size: size)
            XCTAssertEqual(custom - text, 32, accuracy: 1)
        }
        let compact = SettingsSectionGroup { Text(verbatim: "Connected") }
        XCTAssertEqual(height(compact, width: 350, size: .large), 52, accuracy: 1)
    }

    func testDescribedControlsKeepPlainRowClearanceAndOneTrailingDivider() async throws {
        final class Frames {
            var plain = CGRect.zero
            var group = CGRect.zero
            var described = CGRect.zero
            var description = CGRect.zero
            var automatic = CGRect.zero
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let frames = Frames()
                window.frame = CGRect(x: 0, y: 0, width: width, height: 1100)
                window.rootViewController = UIHostingController(rootView:
                    VStack(spacing: 28) {
                        SettingsSectionGroup {
                            Toggle("Prefer lossless audio", isOn: .constant(true))
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.plain = $0 }
                        SettingsSectionGroup {
                            SettingsDescribedControl {
                                Toggle("Prefer lossless audio", isOn: .constant(true))
                            } description: {
                                Text("Only applies when audio needs conversion. Turn off for surround sound over regular HDMI ARC.")
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.description = $0 }
                            }
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.described = $0 }
                            Toggle("Next setting", isOn: .constant(false))
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.group = $0 }
                        SettingsSectionGroup {
                            AutomaticSignInToggle(settings: .init(isEnabled: .constant(true)))
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.automatic = $0 }
                    }
                    .padding(16)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.gradientBackgroundsEnabled, false)
                    .background(Color.black)
                )
                window.makeKeyAndVisible()
                try await settle(window)
                let controls = switches(in: window).map { $0.convert($0.bounds, to: window) }.sorted { $0.minY < $1.minY }
                XCTAssertEqual(controls.count, 4)
                guard controls.count == 4 else { continue }
                XCTAssertEqual(controls[1].minY - frames.group.minY,
                               controls[0].minY - frames.plain.minY, accuracy: 1,
                               "A description must not remove the toggle's top inset.")
                XCTAssertGreaterThan(frames.description.minY, controls[1].maxY)
                XCTAssertEqual(frames.described.maxY - frames.description.maxY, 8, accuracy: 1,
                               "Descriptions share the normal row's bottom padding.")
                if size == .large {
                    XCTAssertEqual(controls[3].minY - frames.automatic.minY,
                                   controls[0].minY - frames.plain.minY, accuracy: 1,
                                   "Automatically Sign In must use the shared described-row clearance.")
                    XCTAssertEqual(controls[1].minY - frames.group.minY,
                                   frames.described.maxY + 4 - frames.description.maxY, accuracy: 1,
                                   "The toggle and description share balanced outer padding.")
                    XCTAssertLessThan(frames.description.minY - controls[1].maxY,
                                      frames.described.maxY + 4 - frames.description.maxY,
                                      "Supporting text must sit closer to its control than to the divider.")
                }
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let cg = try XCTUnwrap(image.cgImage)
                var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
                let context = try XCTUnwrap(CGContext(data: &bytes, width: cg.width, height: cg.height,
                    bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                let scale = image.scale
                let x = Int((frames.group.maxX - 4) * scale)
                let firstY = Int((frames.group.minY + 12) * scale)
                let lastY = Int((frames.described.maxY + 6) * scale)
                let edges = (firstY..<lastY).filter { y in
                    let value = Int(bytes[(y * cg.width + x) * 4])
                    let before = Int(bytes[((y - 2) * cg.width + x) * 4])
                    let after = Int(bytes[((y + 2) * cg.width + x) * 4])
                    return value > max(before, after) + 8
                }
                XCTAssertFalse(edges.isEmpty, "The complete described row still needs a divider.")
                XCTAssertTrue(edges.allSatisfy { CGFloat($0) / scale > frames.description.maxY },
                              "No divider may split the toggle from its description.")
                let attachment = XCTAttachment(image: image)
                attachment.name = "Described settings \(width) \(size)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testSettingsIconsMatchPrimaryTitlesInLightAndDarkThemes() throws {
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content:
                SettingsSectionGroup {
                    Button {} label: {
                        Label("Appearance", systemImage: "paintpalette.fill")
                    }
                    .settingsActionRow()
                    Button {} label: {
                        Label("Profiles", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .settingsActionRow()
                }
                .frame(width: 358)
                .environment(\.themePalette, scheme == .dark ? .dark : .light)
                .environment(\.colorScheme, scheme)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.gradientBackgroundsEnabled, false)
            )
            renderer.scale = 3
            let image = try XCTUnwrap(renderer.uiImage)
            let cgImage = try XCTUnwrap(image.cgImage)
            let width = cgImage.width
            let height = cgImage.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            func strongestInk(in columns: Range<Int>) -> Int {
                let values = (12 * 3..<40 * 3).flatMap { y in
                    columns.map { x in Int(bytes[(y * width + x) * 4]) }
                }
                return scheme == .dark ? values.max()! : values.min()!
            }
            XCTAssertEqual(
                strongestInk(in: 16 * 3..<46 * 3),
                strongestInk(in: 70 * 3..<150 * 3),
                accuracy: 3,
                "Leading icons should have the same foreground strength as titles."
            )
            let attachment = XCTAttachment(image: image)
            attachment.name = "Settings monochrome icons \(scheme)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testSettingsListAndScrollShareMarginsAndSectionSpacing() async throws {
        final class Frames {
            var first = CGRect.zero
            var second = CGRect.zero
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            for scroll in [false, true] {
                for size in [DynamicTypeSize.large, .accessibility3] {
                    let frames = Frames()
                    let groups = Group {
                        SettingsSectionGroup {
                            Button {} label: { Label("Appearance", systemImage: "paintpalette") }
                                .settingsActionRow()
                            Button {} label: { Label("Language", systemImage: "globe") }
                                .settingsActionRow()
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.first = $0 }
                        // Geometry instrumentation wraps the row; retain the group's List traits.
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        SettingsSectionGroup {
                            Toggle("Auto switch", isOn: .constant(true))
                            SettingsControlMenu("Appearance", value: Text("System")) {
                                Button("System") {}
                            }
                        } footer: {
                            Text("Shared settings stay consistent.")
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.second = $0 }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                    window.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
                    window.rootViewController = UIHostingController(rootView:
                        Group {
                            if scroll {
                                SettingsPageScroll { groups }
                            } else {
                                SettingsPageList { groups }
                            }
                        }
                        .environment(\.themePalette, .dark)
                        .environment(\.colorScheme, .dark)
                        .environment(\.dynamicTypeSize, size)
                        .environment(\.gradientBackgroundsEnabled, false)
                    )
                    window.makeKeyAndVisible()
                    try await settle(window)
                    XCTAssertEqual(frames.first.minX, 16, accuracy: 1)
                    XCTAssertEqual(frames.first.width, width - 32, accuracy: 1)
                    XCTAssertEqual(frames.second.minX, frames.first.minX, accuracy: 1)
                    XCTAssertEqual(frames.second.minY - frames.first.maxY, 28, accuracy: 1)
                    XCTAssertGreaterThanOrEqual(frames.first.height, 104)
                    if size == .large {
                        let nativeSwitch = try XCTUnwrap(switches(in: window).first)
                        let frame = nativeSwitch.convert(nativeSwitch.bounds, to: window)
                        XCTAssertEqual(frame.midY - frames.second.minY, 26, accuracy: 1)
                    }
                    let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    })
                    attachment.name = "Settings-layout-\(Int(width))-scroll-\(scroll)-\(size)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
            }
        }
    }

    func testSettingsSeparatorsFollowLabelsAndMirrorWithoutCrossingIcons() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for hasIcon in [true, false] {
                let renderer = ImageRenderer(content:
                    SettingsSectionGroup {
                        ForEach(0..<2) { _ in
                            Button {} label: {
                                if hasIcon {
                                    Label("Appearance", systemImage: "paintpalette")
                                } else {
                                    Text("Appearance")
                                }
                            }
                            .settingsActionRow()
                        }
                    }
                    .frame(width: 358)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.layoutDirection, direction)
                    .environment(\.dynamicTypeSize, .large)
                    .environment(\.displayScale, 3)
                    .environment(\.gradientBackgroundsEnabled, false)
                    .background(Color.black)
                )
                renderer.scale = 3
                let image = try XCTUnwrap(renderer.uiImage)
                let cgImage = try XCTUnwrap(image.cgImage)
                XCTAssertEqual(image.size.height, 104, accuracy: 1)
                let width = cgImage.width
                let height = cgImage.height
                var bytes = [UInt8](repeating: 0, count: width * height * 4)
                let context = try XCTUnwrap(CGContext(
                    data: &bytes, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                func dividerContrast(atLeading x: CGFloat) -> Int {
                    let column = Int((direction == .leftToRight ? x : 358 - x) * 3)
                    let background = Int(bytes[((height / 2 - 8) * width + column) * 4])
                    return (-2...2).map { offset in
                        abs(Int(bytes[((height / 2 + offset) * width + column) * 4]) - background)
                    }.max() ?? 0
                }
                XCTAssertLessThan(dividerContrast(atLeading: 8), 3)
                if hasIcon {
                    XCTAssertLessThan(dividerContrast(atLeading: 32), 3, "Do not draw under the icon.")
                } else {
                    XCTAssertGreaterThan(dividerContrast(atLeading: 32), 3, "Text-only rows start at the text inset.")
                }
                XCTAssertGreaterThan(dividerContrast(atLeading: 120), 3)
                XCTAssertGreaterThan(dividerContrast(atLeading: 340), 3, "Continue to the trailing group edge.")
                let attachment = XCTAttachment(image: image)
                attachment.name = "Settings group icons=\(hasIcon) direction=\(direction)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testCinemaPreviewsEnableAutomaticOnShareOnlyPhoneAndTabletProfiles() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "CinemaPreviewsMobile-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        let share = Account(
            server: MediaServer(
                id: "share", name: "Videos", baseURL: URL(string: "smb://example.invalid")!, provider: .mediaShare
            ),
            userID: "viewer", userName: "Viewer", deviceID: "test"
        )
        let support = try XCTUnwrap(CinemaPreviewSettingsSupport(
            isKids: false, accounts: [share], libraries: .idle, disabledLibraryKeys: []
        ))
        for width: CGFloat in [390, 834] {
            let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer-\(Int(width))")
            let model = PlaybackSettingsModel(store: store)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
            window.rootViewController = UIHostingController(rootView:
                CinemaPreviewSettingsPage(model: model)
                    .environment(\.cinemaPreviewSupport, support)
                    .environment(\.themePalette, .dark)
            )
            window.makeKeyAndVisible()
            try await settle(window)
            XCTAssertEqual(switches(in: window).count, 3)
            model.settings.cinemaPreviews.isEnabled = false
            try await settle(window)
            let toggle = try XCTUnwrap(switches(in: window).first)
            toggle.setOn(true, animated: false)
            toggle.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertEqual(store.load().cinemaPreviews, .init(source: .automatic, trailerCount: 1))
            let controls = switches(in: window).sorted {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
            XCTAssertEqual(controls.count, 3)
            let hideTrailers = try XCTUnwrap(controls.last)
            hideTrailers.setOn(false, animated: false)
            hideTrailers.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertTrue(store.load().cinemaPreviews.hideWatchedMovies)
            XCTAssertFalse(store.load().cinemaPreviews.hideWatchedTrailers)
        }
    }

    func testPlayerTabsUseFiveIndependentNativeSwitchesAtPhoneAndTabletWidths() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "PlayerTabsMobile-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        let model = PlaybackSettingsModel(store: store)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            model.settings = .default
            window.frame = CGRect(x: 0, y: 0, width: width, height: 844)
            window.rootViewController = UIHostingController(rootView:
                NavigationStack {
                    PlayerTabSettingsView(model: model)
                }
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await settle(window)
            let controls = listedSwitches(in: window).sorted {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
            XCTAssertEqual(controls.count, 5)
            let text = try captureText(window, name: "Player-tabs-settings-mobile-\(Int(width))")
            for label in ["Player tabs", "Chapters", "Cast", "Episodes", "Playlist", "Continue Watching"] {
                XCTAssertTrue(text.localizedCaseInsensitiveContains(label), text)
            }
            XCTAssertFalse(text.contains("Info"), text)
            for (index, control) in controls.enumerated() {
                XCTAssertTrue(control.isOn)
                try assertGreenOnState(control, in: window)
                control.setOn(false, animated: false)
                control.sendActions(for: .valueChanged)
                try await settle(window)
                for (otherIndex, tab) in PlayerOptionalTab.allCases.enumerated() {
                    XCTAssertEqual(
                        model.settings[keyPath: tab.visibilityKeyPath], otherIndex > index,
                        "Changing one native switch must not toggle a sibling."
                    )
                }
                XCTAssertEqual(store.load(), model.settings)
            }
            XCTAssertTrue(model.settings.autoPlayNextEpisode)
            XCTAssertTrue(model.settings.autoPlayNextPlaylistItem)
            XCTAssertTrue(model.settings.showUpNextCard)
        }
    }

    @Observable
    final class Model {
        var isOn = false
        var isDisabled = false
        var writes = 0
        var groupBounds = CGRect.zero
        var controlBounds = CGRect.zero
        var selection = 0
        var amount = 0.5
        var searchRequest: SettingsSearchRequest?

        var binding: Binding<Bool> {
            Binding(
                get: { self.isOn },
                set: { self.isOn = $0; self.writes += 1 }
            )
        }
    }

    @Observable
    final class SkipMarkerNavigation {
        var showsSettings = false
    }

    func testGroupedSettingsUseNativeSwitchesAndPreserveBindings() async throws {
        try await verifyNativeSwitch(grouped: true)
    }

    func testSharedSettingsStyleUsesNativeSwitchesOnMobile() async throws {
        try await verifyNativeSwitch(grouped: false)
    }

    func testArtworkCustomizationUsesTheStandardSettingsPageAndGroups() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "ArtworkSurface-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let cards = CardStyleSettingsModel(store: CardStyleSettingsStore(defaults: defaults))
        let original = cards.artwork
        defer {
            defaults.removePersistentDomain(forName: suite)
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        func capture(_ content: some View, width: CGFloat, light: Bool, inherited: Bool) async throws -> UIImage {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            window.overrideUserInterfaceStyle = light ? .light : .dark
            window.rootViewController = UIHostingController(rootView:
                content
                    .environment(\.themePalette, light ? .light : .dark)
                    .environment(\.colorScheme, light ? .light : .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
                    .environment(\.dynamicTypeSize, .large)
                    .environment(\.gradientBackgroundsEnabled, false)
                    .environment(\.plozzDialogBackgroundOwned, inherited)
                    .background(Color.purple)
            )
            window.makeKeyAndVisible()
            try await Task.sleep(for: .milliseconds(350))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
        }

        func pixels(_ image: UIImage) throws -> [UInt8] {
            let cgImage = try XCTUnwrap(image.cgImage)
            var bytes = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(
                    data: buffer.baseAddress, width: cgImage.width, height: cgImage.height,
                    bitsPerComponent: 8, bytesPerRow: cgImage.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            }
            return bytes
        }

        for width: CGFloat in [390, 834] {
            for (light, inherited) in [(false, false), (true, false), (false, true)] {
                let actual = try await capture(
                    ArtworkCustomizationView(cards: cards), width: width, light: light, inherited: inherited
                )
                let reference = SettingsPageList {
                    SettingsSectionGroup("Home") {
                        ArtworkAreaChoices(area: .home, settings: .constant(original))
                        ArtworkAreaChoices(area: .homeRows, settings: .constant(original))
                    }
                    SettingsSectionGroup("Libraries") {
                        ForEach([ArtworkArea.recommended, .browse, .collections, .playlists]) { area in
                            ArtworkAreaChoices(area: area, settings: .constant(original))
                        }
                    }
                    SettingsSectionGroup("Across the app") {
                        ForEach([ArtworkArea.continueWatching, .search, .watchlist, .details, .episodes,
                                 .playback, .downloads]) { area in
                            ArtworkAreaChoices(area: area, settings: .constant(original))
                        }
                    }
                }
                let expected = try await capture(reference, width: width, light: light, inherited: inherited)
                let actualPixels = try pixels(actual)
                let expectedPixels = try pixels(expected)
                XCTAssertEqual(actualPixels.count, expectedPixels.count)
                let differences = zip(actualPixels, expectedPixels).filter { abs(Int($0) - Int($1)) > 12 }.count
                XCTAssertLessThan(Double(differences) / Double(actualPixels.count), 0.005,
                                  "Artwork must inherit standard margins, row sizing, headers, surfaces and background.")
                let attachment = XCTAttachment(image: actual)
                attachment.name = "Artwork standard Settings \(Int(width)) light=\(light) inherited=\(inherited)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        XCTAssertEqual(cards.artwork, original, "Restyling must not modify artwork preferences.")
    }

    func testSearchReflectionHasSoftEdgesAndGradualEndpoints() {
        XCTAssertEqual(SettingsSearchGlowMotion.falloff(at: 0), 1)
        XCTAssertEqual(SettingsSearchGlowMotion.falloff(at: 1), 0)
        XCTAssertEqual(SettingsSearchGlowMotion.falloff(at: 1.1), 0)
        XCTAssertGreaterThan(SettingsSearchGlowMotion.falloff(at: 0.01), 0.999)
        XCTAssertLessThan(SettingsSearchGlowMotion.falloff(at: 0.99), 0.000001)
        for step in 1...100 {
            XCTAssertLessThanOrEqual(
                SettingsSearchGlowMotion.falloff(at: Double(step) / 100),
                SettingsSearchGlowMotion.falloff(at: Double(step - 1) / 100),
                "Each reflection must dissolve smoothly, without repeated bright bands."
            )
        }
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: 0), 0)
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: SettingsSearchGlowMotion.duration), 0)
        XCTAssertLessThan(SettingsSearchGlowMotion.opacity(at: 0.01), 0.015)
        XCTAssertLessThan(SettingsSearchGlowMotion.opacity(at: SettingsSearchGlowMotion.duration - 0.01), 0.002)
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: 0.9), 1)
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: 1.55), 1,
                       "Spatial movement comparisons must not mistake a global fade for moving reflections.")
    }

    func testSearchArrivalPopBlendsIntoReflectionsBeforeLongFade() {
        XCTAssertEqual(SettingsSearchGlowMotion.delay, 0.35)
        XCTAssertEqual(SettingsSearchGlowMotion.duration, 3.9)
        XCTAssertEqual(SettingsSearchGlowMotion.lifetime, 4.25)
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: 0.16), 1)
        XCTAssertEqual(SettingsSearchGlowMotion.arrivalBoost(at: 0.16), 1)
        XCTAssertGreaterThan(SettingsSearchGlowMotion.arrivalBoost(at: 0.8), 0.6,
                             "The pop must still be blending while the reflections move, not finish as a separate flash.")
        XCTAssertGreaterThan(SettingsSearchGlowMotion.arrivalBoost(at: 1.2), 0.2)
        XCTAssertEqual(SettingsSearchGlowMotion.arrivalBoost(at: 1.76), 0)
        XCTAssertEqual(SettingsSearchGlowMotion.arrivalBoost(at: 3), 0)
        XCTAssertGreaterThan(SettingsSearchGlowMotion.arrivalBoost(at: 0.1601), 0.999999)
        XCTAssertLessThan(SettingsSearchGlowMotion.arrivalBoost(at: 1.7599), 0.000001,
                          "The brightness lift must join the existing reflections without a visible step.")
        for step in 1...300 {
            let before = SettingsSearchGlowMotion.arrivalBoost(at: Double(step - 1) / 100)
            let after = SettingsSearchGlowMotion.arrivalBoost(at: Double(step) / 100)
            XCTAssertLessThanOrEqual(after, before, "The initial pop must decay once, not pulse repeatedly.")
            XCTAssertLessThan(before - after, 0.01,
                              "The longer blend must avoid the previous sharp mid-fade brightness drop.")
        }
    }

    func testSearchFadeOutLastsLongerAndEasesToRest() {
        XCTAssertEqual(SettingsSearchGlowMotion.fadeOutDuration, 1.8)
        let start = SettingsSearchGlowMotion.duration - SettingsSearchGlowMotion.fadeOutDuration
        XCTAssertEqual(start, 2.1, accuracy: 0.000001,
                       "Extend the tail without dimming the existing arrival or settled reflection earlier.")
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: start), 1, accuracy: 0.000001)
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: 3), 0.5, accuracy: 0.000001,
                       "The glow must still be halfway through its fade at the previous endpoint.")
        XCTAssertLessThan(1 - SettingsSearchGlowMotion.opacity(at: start + 0.01), 0.0001)
        XCTAssertLessThan(SettingsSearchGlowMotion.opacity(at: SettingsSearchGlowMotion.duration - 0.01), 0.0001)
        for step in 1...180 {
            let before = SettingsSearchGlowMotion.opacity(at: start + Double(step - 1) / 100)
            let after = SettingsSearchGlowMotion.opacity(at: start + Double(step) / 100)
            XCTAssertLessThanOrEqual(after, before)
            XCTAssertLessThan(before - after, 0.009, "The fade must not drop sharply between frames.")
        }
        XCTAssertEqual(SettingsSearchGlowMotion.opacity(at: SettingsSearchGlowMotion.duration), 0)
    }

    func testSearchGlowHDRUsesExpectedLinearHeadroom() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("HDR colors require iOS 26.") }
        let emission = SettingsSearchGlowHDR.emission.resolveHDR(in: EnvironmentValues())
        XCTAssertEqual(emission.linearRed, 2.25, accuracy: 0.0001)
        XCTAssertEqual(emission.linearGreen, 2.25, accuracy: 0.0001)
        XCTAssertEqual(emission.linearBlue, 2.25, accuracy: 0.0001)
        XCTAssertEqual(emission.opacity, 1)
        XCTAssertEqual(try XCTUnwrap(emission.headroom), 2.25, accuracy: 0.0001)
    }

    func testSearchGlowHDRSurvivesCanvasMaskCompositing() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("HDR colors require iOS 26.") }
        func renderedPixel(hdr: Bool, opacity: Double) throws -> [Float] {
            let renderer = ImageRenderer(content:
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(opacity)))
                }
                    .modifier(SettingsSearchGlowHDR(enabled: hdr))
                    .frame(width: 16, height: 16)
                    .background(.black)
            )
            renderer.colorMode = .extendedLinear
            renderer.allowedDynamicRange = .high
            let image = try XCTUnwrap(renderer.cgImage)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
            var pixel = [Float](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16,
                space: space, bitmapInfo: CGBitmapInfo.floatComponents.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            XCTAssertTrue(context.setEDRTargetHeadroom(2.25))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return pixel
        }
        for opacity in [1.0, 0.5, 0.25] {
            let standard = try renderedPixel(hdr: false, opacity: opacity)
            let hdr = try renderedPixel(hdr: true, opacity: opacity)
            XCTAssertGreaterThan(standard[0], 0)
            XCTAssertEqual(hdr[0], standard[0] * 2.25, accuracy: 0.01,
                           "HDR emission must survive the mask at opacity \(opacity): SDR=\(standard), HDR=\(hdr)")
            XCTAssertEqual(hdr[0], hdr[1], accuracy: 0.001)
            XCTAssertEqual(hdr[1], hdr[2], accuracy: 0.001)
            if opacity == 1 { XCTAssertGreaterThan(hdr[0], 1.5) }
        }
    }

    func testSearchReflectionsDriftGentlyAndIndependently() {
        for phase in stride(from: 0.0, to: 2 * .pi, by: .pi / 4) {
            for time in stride(from: 0.0, through: SettingsSearchGlowMotion.duration - 0.1, by: 0.1) {
                let before = SettingsSearchGlowMotion.reflections(at: time, phase: phase)
                let after = SettingsSearchGlowMotion.reflections(at: time + 0.1, phase: phase)
                XCTAssertEqual(before.count, 2, "Use a few broad reflections, not a repeating border pattern.")
                for (first, last) in zip(before, after) {
                    XCTAssertGreaterThan(first.radius, 0.6)
                    XCTAssertGreaterThan(first.strength, 0)
                    XCTAssertLessThan(first.strength, 1)
                    XCTAssertLessThan(hypot(last.center.x - first.center.x, last.center.y - first.center.y), 0.015,
                                      "Reflection movement must be gentle, without random frame-to-frame jumps.")
                    XCTAssertLessThan(abs(last.strength - first.strength), 0.02)
                }
            }
        }
        let first = SettingsSearchGlowMotion.reflections(at: 0.7, phase: 0)
        let later = SettingsSearchGlowMotion.reflections(at: 1.35, phase: 0)
        XCTAssertGreaterThan(later[0].center.x - first[0].center.x, 0.04)
        XCTAssertLessThan(later[1].center.x - first[1].center.x, -0.02)
        XCTAssertGreaterThan(later[0].strength, first[0].strength)
        XCTAssertLessThan(later[1].strength, first[1].strength)
    }

    private func pixel(_ image: UIImage, _ point: CGPoint) throws -> [Int] {
        let crop = try XCTUnwrap(image.cgImage?.cropping(to:
            CGRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes.prefix(3).map(Int.init)
    }

    func testSearchGlowMovesNeutrallyAndRespectsReducedEffects() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        func capture() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
        }

        for (light, reducedMotion, reducedEffects, active) in [
            (false, false, false, true), (true, false, false, true),
            (false, true, false, true), (false, false, true, true),
            (false, false, false, false)
        ] {
            let model = Model()
            var appearedAt: ContinuousClock.Instant?
            let animates = !reducedMotion && !reducedEffects && active
            let width: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 744 : 300
            window.frame = CGRect(x: 0, y: 0, width: width + 90, height: 400)
            window.rootViewController = UIHostingController(rootView:
                SettingsSearchGlow(shape: RoundedRectangle(cornerRadius: 18), phase: 0)
                    .onAppear { appearedAt = .now }
                    .frame(width: width, height: 100)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        model.controlBounds = $0
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(light ? Color.white : .black)
                    .environment(\.themePalette, light ? .light : .dark)
                    .environment(\.colorScheme, light ? .light : .dark)
                    .environment(\.scenePhase, active ? .active : .inactive)
                    .environment(\._accessibilityReduceMotion, reducedMotion)
                    .environment(\.plozzReduceTransparency, reducedEffects)
            )
            window.makeKeyAndVisible()
            let appearanceDeadline = ContinuousClock.now.advanced(by: .seconds(2))
            while appearedAt == nil && ContinuousClock.now < appearanceDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let mountedAt = try XCTUnwrap(appearedAt, "Measure the cue from its appearance, not window creation.")
            func captureFrame(at time: Double) async throws -> UIImage {
                try await ContinuousClock().sleep(until: mountedAt.advanced(by: .seconds(time)))
                return capture()
            }
            try await ContinuousClock().sleep(until: mountedAt.advanced(by: .milliseconds(150)))
            window.layoutIfNeeded()
            let bounds = model.controlBounds
            XCTAssertEqual(bounds.width, width)
            let beforeStart = capture()
            let first = try await captureFrame(at: SettingsSearchGlowMotion.delay + 0.25)
            let second = try await captureFrame(at: SettingsSearchGlowMotion.delay + 0.9)
            let third = try await captureFrame(at: SettingsSearchGlowMotion.delay + 1.55)
            let settled = try await captureFrame(at: SettingsSearchGlowMotion.delay + 1.85)
            let edge: [CGPoint] = (1...9).flatMap { index -> [CGPoint] in
                let x = bounds.minX + width * CGFloat(index) / 10
                return [CGPoint(x: x, y: bounds.minY + 1), CGPoint(x: x, y: bounds.maxY - 2)]
            }
            var movement = 0
            for point in edge + [CGPoint(x: bounds.midX, y: bounds.midY)] {
                XCTAssertEqual(try pixel(beforeStart, point)[0], light ? 255 : 0, accuracy: 2,
                               "The complete cue must initially be invisible, including accessibility fallbacks.")
            }
            for point in edge {
                let before = try pixel(first, point)
                let after = try pixel(second, point)
                movement += abs(before[0] - after[0])
                XCTAssertLessThanOrEqual((before.max() ?? 0) - (before.min() ?? 0), 2,
                                         "The arrival pop must remain neutral in both appearances.")
                XCTAssertLessThanOrEqual((after.max() ?? 0) - (after.min() ?? 0), 2,
                                         "The search glow must remain neutral in both appearances.")
            }
            if animates {
                XCTAssertGreaterThan(movement, 40, "The arrival pop must visibly settle into the reflections.")
                let background = light ? 255 : 0
                func brightestPosition(_ image: UIImage, y: CGFloat) throws -> CGFloat {
                    let samples = try (1...39).map { index in
                        let x = bounds.minX + width * CGFloat(index) / 40
                        return (x: x, contrast: abs(try pixel(image, CGPoint(x: x, y: y))[0] - background))
                    }
                    return try XCTUnwrap(samples.max { $0.contrast < $1.contrast }).x
                }
                XCTAssertGreaterThan(
                    try brightestPosition(third, y: bounds.minY + 1) - brightestPosition(second, y: bounds.minY + 1),
                    width * 0.02, "The upper reflection must move while the arrival brightness is fading."
                )
                XCTAssertLessThan(
                    try brightestPosition(third, y: bounds.maxY - 2) - brightestPosition(second, y: bounds.maxY - 2),
                    -width * 0.01, "The lower reflection must continue drifting in the opposite direction."
                )
                let contrasts = try edge.map { abs(try pixel(settled, $0)[0] - background) }
                let weakest = try XCTUnwrap(contrasts.min())
                let strongest = try XCTUnwrap(contrasts.max())
                XCTAssertLessThan(weakest, 20, "Unlit edges should blend into the surface, not form a continuous rim.")
                XCTAssertGreaterThan(strongest, light ? 65 : 110,
                                     "Dark reflections must visibly exceed the previous dim glow even in SDR captures.")
                XCTAssertLessThan(strongest, light ? 140 : 195,
                                  "Fine edge reflections must remain below a solid white border.")
                XCTAssertGreaterThan(Double(strongest) / Double(max(1, weakest)), 2.5,
                                     "Edge reflections must remain localized rather than evenly outlining the row.")
                let surface = CGPoint(x: bounds.minX + width * 0.3, y: bounds.minY + bounds.height * 0.25)
                XCTAssertGreaterThan(abs(try pixel(settled, surface)[0] - background), light ? 25 : 60,
                                     "The broad surface reflection must be visible, not just its edge.")
                let center = CGPoint(x: bounds.midX, y: bounds.midY)
                if !light {
                    XCTAssertGreaterThan(try pixel(first, center)[0], 60,
                                         "The arrival must pop visibly without depending on HDR display headroom.")
                }
                XCTAssertGreaterThan(
                    abs(try pixel(first, center)[0] - background),
                    abs(try pixel(settled, center)[0] - background) + 12,
                    "The initial brightness pop must be stronger than the settled reflection."
                )
                XCTAssertGreaterThan(
                    abs(try pixel(second, center)[0] - background),
                    abs(try pixel(settled, center)[0] - background) + 6,
                    "The intermediate frame must retain a visible brightness tail instead of dropping straight to the settled effect."
                )
                let above = try pixel(settled, CGPoint(x: bounds.maxX - 2, y: bounds.midY - 1))[0]
                let middle = try pixel(settled, CGPoint(x: bounds.maxX - 2, y: bounds.midY))[0]
                let below = try pixel(settled, CGPoint(x: bounds.maxX - 2, y: bounds.midY + 1))[0]
                XCTAssertEqual(Double(middle), Double(above + below) / 2, accuracy: 3,
                               "Reflections may slope across the edge, but must not expose a brightness jump.")
            } else {
                XCTAssertEqual(movement, 0, "Reduced effects and inactive scenes must use a steady outline.")
            }
            for point in [CGPoint(x: bounds.minX - 1, y: bounds.midY),
                          CGPoint(x: bounds.minX + 1, y: bounds.minY + 1)] {
                XCTAssertEqual(try pixel(second, point)[0], light ? 255 : 0,
                               "Glow must stay inside the row, including its rounded corners.")
                XCTAssertEqual(try pixel(first, point)[0], light ? 255 : 0,
                               "The brighter arrival must also stay inside the row.")
            }
            for (name, image) in [
                ("waiting", beforeStart), ("arrival", first), ("blending-first", second),
                ("blending-later", third), ("settled", settled)
            ] {
                let attachment = XCTAttachment(image: image)
                attachment.name = "Search glow \(name) width=\(Int(width)) light=\(light) motion=\(reducedMotion) effects=\(reducedEffects) active=\(active)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            if animates {
                let fading = try await captureFrame(at: SettingsSearchGlowMotion.delay + 3)
                let tail = try await captureFrame(at: SettingsSearchGlowMotion.delay + 3.6)
                let background = light ? 255 : 0
                let fadingContrast = try XCTUnwrap(edge.map { abs(try pixel(fading, $0)[0] - background) }.max())
                let tailContrast = try XCTUnwrap(edge.map { abs(try pixel(tail, $0)[0] - background) }.max())
                XCTAssertGreaterThan(fadingContrast, 20, "The reflection must remain visible past its former endpoint.")
                XCTAssertGreaterThan(tailContrast, 0, "The extended tail must remain visible before its final fade.")
                XCTAssertLessThan(tailContrast, fadingContrast / 2, "The tail must taper away, not linger at full brightness.")
                for (name, image) in [("fading", fading), ("tail", tail)] {
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "Search glow \(name) width=\(Int(width)) light=\(light)"
                    attachment.lifetime = .keepAlways
                    add(attachment)
                }
                let expired = try await captureFrame(at: SettingsSearchGlowMotion.lifetime + 0.2)
                for point in edge {
                    XCTAssertEqual(try pixel(expired, point)[0], light ? 255 : 0, accuracy: 2,
                                   "The glow must finish fading before the extended landing ends.")
                }
            }
            XCTAssertEqual(model.controlBounds, bounds, "Animation must not change row geometry.")
        }
    }

    func testSearchHighlightCoversRowPaddingWithoutHighlightingNeighbors() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .dark
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }

        func capture() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
        }

        func red(_ image: UIImage, at point: CGPoint) throws -> Int {
            let crop = try XCTUnwrap(image.cgImage?.cropping(to:
                CGRect(x: point.x.rounded(.down), y: point.y.rounded(.down), width: 1, height: 1)))
            var pixel = [UInt8](repeating: 0, count: 4)
            let context = try XCTUnwrap(CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Int(pixel[0])
        }

        for width: CGFloat in [390, 834] {
            for (layout, kind) in [
                ("group-list", "toggle"), ("group-scroll", "toggle"),
                ("group-scroll", "menu"), ("group-scroll", "stepper"),
                ("group-scroll", "slider"), ("group-scroll", "button"),
                ("nested-group-scroll", "toggle"), ("nested-anchor-scroll", "menu"),
                ("native-list", "toggle"), ("native-clear-row", "toggle"), ("native-form", "menu"),
                ("native-nested-anchor", "toggle"), ("hero-scroll", "toggle"),
                ("standalone-scroll", "button"), ("accessibility-scroll", "menu"),
                ("disabled-scroll", "toggle")
            ] {
                let grouped = !layout.hasPrefix("native")
                let scrolls = layout.hasSuffix("scroll")
                let model = Model()
                let suite = "SearchHighlight-\(UUID())"
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let hero = HeroSettingsModel(store: HeroSettingsStore(defaults: defaults))
                hero.settings.isEnabled = false
                let request = SettingsSearchRequest(targetID: layout == "hero-scroll" ? "hero-enabled" : "target")
                window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
                let rawTarget = searchHighlightControl(kind, model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        model.controlBounds = $0
                    }
                let target = rawTarget.settingsSearchAnchor("target", clearListRowBackground: layout == "native-clear-row")
                let anchoredTarget = Group {
                    if layout.contains("nested-anchor") {
                        target.settingsSearchAnchor("another-target")
                    } else {
                        target
                    }
                }
                let group = SettingsSectionGroup {
                    anchoredTarget
                    Text("Neighbor")
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    model.groupBounds = $0
                }
                let rows = Group {
                    if layout == "hero-scroll" {
                        HeroSettingsControls(libraries: [], accounts: [])
                            .environment(hero)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                model.groupBounds = $0
                            }
                        Text("Neighbor")
                    } else if layout == "standalone-scroll" {
                        rawTarget
                            .buttonStyle(.plain)
                            .padding(16)
                            .contentShape(Rectangle())
                            .settingsSearchAnchor("target")
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                                model.groupBounds = $0
                            }
                        Text("Neighbor")
                    } else if grouped {
                        if layout == "nested-group-scroll" {
                            SettingsSectionGroup { group }
                        } else {
                            group
                        }
                    } else {
                        anchoredTarget
                            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                        Text("Neighbor")
                    }
                }
                window.rootViewController = UIHostingController(rootView:
                    NavigationStack {
                        Group {
                            if scrolls {
                                ScrollView { rows }
                            } else if layout == "native-form" {
                                Form { rows }
                            } else {
                                List { rows }
                            }
                        }
                        .settingsPageSurface(horizontalInset: 0)
                    }
                    .environment(request)
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.gradientBackgroundsEnabled, false)
                    .environment(\._accessibilityReduceMotion, true)
                    .environment(\.dynamicTypeSize, layout == "accessibility-scroll" ? .accessibility3 : .large)
                    .disabled(layout == "disabled-scroll")
                )
                window.makeKeyAndVisible()
                let deadline = ContinuousClock.now + .seconds(5)
                while !request.revealed, ContinuousClock.now < deadline {
                    try await settle(window)
                }
                XCTAssertTrue(request.revealed)
                try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.delay))
                try await settle(window)
                let controlBounds: CGRect
                if layout == "hero-scroll" {
                    let control = try XCTUnwrap(switches(in: window).first)
                    controlBounds = control.convert(control.bounds, to: window)
                } else {
                    controlBounds = model.controlBounds
                }
                XCTAssertGreaterThan(controlBounds.width, 0)
                let cellBounds: CGRect
                if grouped {
                    cellBounds = model.groupBounds
                } else {
                    let cell = try XCTUnwrap(searchHighlightCell(
                        at: CGPoint(x: controlBounds.midX, y: controlBounds.midY), in: window
                    ))
                    cellBounds = cell.convert(cell.bounds, to: window)
                }
                let paddingPoints = [
                    CGPoint(x: cellBounds.minX + 8, y: controlBounds.midY),
                    CGPoint(x: cellBounds.maxX - 8, y: controlBounds.midY),
                    CGPoint(x: cellBounds.midX, y: controlBounds.minY - 6),
                    CGPoint(x: cellBounds.midX, y: controlBounds.maxY + 6)
                ]
                let neighbor = CGPoint(x: cellBounds.midX, y: controlBounds.maxY + 32)
                let highlighted = capture()
                let attachment = XCTAttachment(image: highlighted)
                attachment.name = "search-row-highlight-\(layout)-\(kind)-\(Int(width))"
                attachment.lifetime = .keepAlways
                add(attachment)
                try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.lifetime + 0.2))
                try await settle(window)
                let normal = capture()
                let interior = CGPoint(
                    x: cellBounds.minX + cellBounds.width * 0.6, y: controlBounds.minY + 2
                )
                let interiorDelta = try red(highlighted, at: interior) - red(normal, at: interior)
                for point in paddingPoints {
                    let delta = try red(highlighted, at: point) - red(normal, at: point)
                    XCTAssertGreaterThan(
                        delta, 10,
                        "Highlight must cover row padding at \(point), layout=\(layout), width=\(width)."
                    )
                    XCTAssertEqual(
                        Double(delta), Double(interiorDelta), accuracy: 3,
                        "One uniform highlight must cover content and padding, layout=\(layout), width=\(width)."
                    )
                }
                XCTAssertEqual(try red(highlighted, at: neighbor), try red(normal, at: neighbor), accuracy: 3)
                if grouped && layout != "standalone-scroll" {
                    let corner = CGPoint(x: cellBounds.minX + 1, y: controlBounds.minY - 11)
                    XCTAssertEqual(try red(highlighted, at: corner), try red(normal, at: corner), accuracy: 3)
                }
                if layout == "nested-group-scroll" {
                    let outerPadding = CGPoint(x: cellBounds.minX - 8, y: controlBounds.midY)
                    XCTAssertEqual(
                        try red(highlighted, at: outerPadding), try red(normal, at: outerPadding), accuracy: 3,
                        "A nested row must consume its highlight instead of lighting up the outer group."
                    )
                }
                if layout != "hero-scroll" { XCTAssertEqual(model.controlBounds, controlBounds) }
                XCTAssertFalse(hero.settings.isEnabled)
                XCTAssertFalse(model.isOn)
                XCTAssertEqual(model.selection, 0)
                XCTAssertEqual(model.amount, 0.5)
                XCTAssertEqual(model.writes, 0, "Revealing a search result must not activate its control.")
            }
        }
    }

    @ViewBuilder
    private func searchHighlightControl(_ kind: String, model: Model) -> some View {
        switch kind {
        case "menu":
            ViewCustomizationMenu(
                id: "target-menu", title: "Target", value: "First",
                selection: Binding(
                    get: { model.selection },
                    set: { model.selection = $0; model.writes += 1 }
                )
            ) {
                Text("First").tag(0)
                Text("Second").tag(1)
            }
        case "stepper":
            Stepper("Target", value: Binding(
                get: { model.selection },
                set: { model.selection = $0; model.writes += 1 }
            ), in: 0...10)
        case "slider":
            Slider(value: Binding(
                get: { model.amount },
                set: { model.amount = $0; model.writes += 1 }
            )) { Text("Target") }
        case "button":
            Button { model.writes += 1 } label: {
                SettingsDisclosureLabel { Text("Target") }
            }
        default:
            Toggle("Target", isOn: model.binding)
        }
    }

    private func searchHighlightCell(at point: CGPoint, in view: UIView) -> UICollectionViewCell? {
        if let list = view as? UICollectionView {
            return list.visibleCells.first { $0.convert($0.bounds, to: view.window).contains(point) }
        }
        for child in view.subviews {
            if let cell = searchHighlightCell(at: point, in: child) { return cell }
        }
        return nil
    }

    func testAdaptiveCardSettingsKeepLabelsAndIndicatorsInFirstViewport() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "CompactCardSettings.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let cards = CardStyleSettingsModel(store: CardStyleSettingsStore(defaults: defaults))
        let indicators = WatchStatusIndicatorSettingsModel(store: WatchStatusIndicatorSettingsStore(defaults: defaults))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        window.rootViewController = UIHostingController(rootView:
            NavigationStack {
                CardAppearanceControls(cards: cards, watchIndicator: indicators)
            }
            .environment(\.themePalette, .dark)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
        )
        window.makeKeyAndVisible()
        for width: CGFloat in [390, 600, 834, 600] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            for mode in WatchStatusIndicator.allCases {
                indicators.indicator = mode
                try await settle(window)
                let text = try captureText(window, name: "adaptive-cards-\(Int(width))-\(mode)")
                for label in ["Labels", "Customize labels", "Watch indicators", "Show unwatched episode count"] {
                    XCTAssertTrue(text.localizedCaseInsensitiveContains(label), text)
                }
                let showsLabelCards = text.contains("Show labels everywhere")
                XCTAssertEqual(showsLabelCards, text.contains("Hide labels everywhere"), text)
                if width < 632 { XCTAssertFalse(showsLabelCards, text) }
                XCTAssertTrue(text.contains("App default"), text)
                XCTAssertEqual(text.contains("Hidden"), width == 834 || mode == .hidden, text)
                XCTAssertEqual(text.contains("Color"), mode != .hidden)
                XCTAssertTrue(indicators.showsUnwatchedEpisodeCount)
            }
        }
    }

    func testCardPickerUsesAvailableWidthAndAccessibilityFallback() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 900, height: 900)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for size in [DynamicTypeSize.large, .accessibility1] {
            for width: CGFloat in [631, 632, 900, 400] {
                window.rootViewController = UIHostingController(rootView:
                    AdaptiveCardSettingsPicker {
                        Text("Side by side")
                    } compact: {
                        Text("Compact menu")
                    }
                    .frame(width: width)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.locale, Locale(identifier: "en_US"))
                )
                window.makeKeyAndVisible()
                try await settle(window)
                let text = try captureText(window, name: "card-picker-fit-\(Int(width))-\(size)")
                let showsChoices = width >= 632 && !size.isAccessibilitySize
                XCTAssertEqual(text.contains("Side by side"), showsChoices, text)
                XCTAssertEqual(text.contains("Compact menu"), !showsChoices, text)
            }
        }
    }

    func testSkipToggleRevealsOnlySettingsLinkAndRetainsProfileChoices() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "SkipSettingsHosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        window.overrideUserInterfaceStyle = .dark
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            store.save(.init(
                skipIntros: .autoDelay, skipMarkersEnabled: false,
                skipContentCategories: [.tvShow, .anime], skipAutomaticDelaySeconds: 12
            ))
            let model = PlaybackSettingsModel(store: store)
            let navigation = SkipMarkerNavigation()
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
            window.rootViewController = UIHostingController(rootView:
                NavigationStack {
                    List {
                        SkipMarkerSettingsControl(model: model, onOpenSettings: { navigation.showsSettings = true })
                    }
                    .navigationDestination(isPresented: Binding(
                        get: { navigation.showsSettings },
                        set: { navigation.showsSettings = $0 }
                    )) {
                        SkipMarkerSettingsView(model: model)
                    }
                }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await settle(window)
            for enabled in [false, true, false, true] {
                XCTAssertEqual(listedSwitches(in: window).count, 1)
                let master = try XCTUnwrap(listedSwitches(in: window).first)
                master.setOn(enabled, animated: false)
                master.sendActions(for: .valueChanged)
                try await settle(window)
                XCTAssertEqual(model.settings.skipMarkersEnabled, enabled)
                XCTAssertEqual(listedSwitches(in: window).count, 1)
                let text = try captureText(window, name: "skip-marker-link-\(Int(width))-\(enabled)")
                XCTAssertTrue(text.contains("Skip intros, credits & more"), text)
                XCTAssertEqual(text.contains("Customize"), enabled, text)
                XCTAssertFalse(text.contains("Skip markers"), text)
                for label in ["Behavior", "Show skip button", "Skip after", "Set each marker separately",
                              "Intros", "Credits", "Use community markers"] {
                    XCTAssertFalse(text.contains(label), text)
                }
                XCTAssertEqual(store.load().skipContentCategories, [.tvShow, .anime])
                XCTAssertEqual(store.load().skipAutomaticDelaySeconds, 12)
                XCTAssertEqual(store.load().skipIntros, .autoDelay)
                XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load(), .default)
            }
            navigation.showsSettings = true
            try await Task.sleep(for: .milliseconds(500))
            try await settle(window)
            let child = try await skipMarkerPageText(in: window, name: "skip-marker-navigation-\(Int(width))")
            for label in ["Default behavior", "Skip after", "12 seconds", "Intros", "Credits",
                          "Recaps", "Previews", "Commercials"] {
                XCTAssertTrue(child.contains(label), child)
            }
            navigation.showsSettings = false
            try await Task.sleep(for: .milliseconds(500))
            try await settle(window)
            XCTAssertEqual(listedSwitches(in: window).count, 1)
            XCTAssertTrue(model.settings.skipMarkersEnabled)
        }
    }

    func testSkipMarkerPageEditsNativePerMarkerTimingWithoutSeparateMode() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "SkipMarkerPageHosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        window.overrideUserInterfaceStyle = .dark
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            store.save(.init(
                skipIntros: .on, skipAutomaticDelaySeconds: 12,
                skipMarkerRules: [.movie: [.intro: .init(mode: .autoDelay, automaticDelaySeconds: 12)]]
            ))
            let model = PlaybackSettingsModel(store: store)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
            window.rootViewController = UIHostingController(rootView:
                NavigationStack {
                    SkipMarkerContentSettingsView(model: model, kind: .intro)
                }
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await settle(window)
            let automatic = try captureText(window, name: "skip-settings-automatic-\(Int(width))")
            for label in ["Intros", "Skip after", "12 seconds", "Show skip button (default)",
                          "Movies", "TV Shows", "Anime"] {
                XCTAssertTrue(automatic.contains(label), "Missing \(label): \(automatic)")
            }
            XCTAssertFalse(automatic.contains("Set each marker separately"), automatic)
            XCTAssertFalse(automatic.contains("When your server has no intro or credits marker"), automatic)
            let stepper = try XCTUnwrap(firstStepper(in: window))
            stepper.value += stepper.stepValue
            stepper.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertEqual(model.settings.configuredSkipDelay(for: .intro, category: .movie), 13)
            XCTAssertEqual(store.load().configuredSkipDelay(for: .intro, category: .movie), 13)
            XCTAssertEqual(store.load().configuredSkipDelay(for: .intro, category: .anime), 12)
            XCTAssertEqual(store.load().configuredSkipDelay(for: .credits), 12)
            model.settings.setSkipAutomaticDelay(29, for: .intro, category: .movie)
            try await settle(window)
            for _ in 0..<2 {
                stepper.value += stepper.stepValue
                stepper.sendActions(for: .valueChanged)
                try await settle(window)
                XCTAssertEqual(model.settings.configuredSkipDelay(for: .intro, category: .movie), 30)
            }
            model.settings.setSkipAutomaticDelay(1, for: .intro, category: .movie)
            try await settle(window)
            for _ in 0..<2 {
                stepper.value -= stepper.stepValue
                stepper.sendActions(for: .valueChanged)
                try await settle(window)
                XCTAssertEqual(model.settings.configuredSkipDelay(for: .intro, category: .movie), 1)
                XCTAssertEqual(model.settings.skipMarkerModes(for: .movie).mode(for: .intro), .autoDelay)
            }
            let movie = SkipMarkerRuleControls(model: model, scope: .content(.intro, .movie))
            movie.behavior.wrappedValue = .instant
            try await settle(window)
            XCTAssertNil(firstStepper(in: window))
            XCTAssertTrue(try captureText(window, name: "skip-settings-immediate-\(Int(width))").contains("Skip instantly"))
            movie.behavior.wrappedValue = .manual
            try await settle(window)
            let manual = try captureText(window, name: "skip-settings-manual-\(Int(width))")
            XCTAssertTrue(manual.contains("Show skip button"), manual)
            XCTAssertFalse(manual.contains("Skip after"), manual)
            model.settings.skipContentCategories.remove(.anime)
            try await settle(window)
            XCTAssertTrue(try captureText(window, name: "skip-anime-disabled-\(Int(width))")
                .contains("Disabled on the previous page."))
            window.rootViewController = UIHostingController(rootView:
                NavigationStack { SkipMarkerSettingsView(model: model) }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            try await settle(window)
            let page = try await skipMarkerPageText(in: window, name: "skip-marker-page-\(Int(width))")
            for label in ["Intros", "Credits", "Recaps", "Previews", "Commercials",
                          "Use community markers", "From IntroDB", "your server has none", "Shares"] {
                XCTAssertTrue(page.contains(label), page)
            }
            XCTAssertFalse(page.contains("Set each marker separately"), page)
            XCTAssertEqual(store.load().skipContentCategories, Set(ContentCategory.allCases).subtracting([.anime]))
            XCTAssertEqual(store.load().configuredSkipDelay(for: .intro, category: .movie), 0)
            XCTAssertEqual(store.load().configuredSkipDelay(for: .credits), 12)
            XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load(), .default)
        }
    }

    func testSharedSkipDefaultAndSingleAnimeExceptionAtPhoneAndTabletWidths() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "SkipDefaultHosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = PlaybackSettingsStore(defaults: defaults, namespace: "viewer")
        window.overrideUserInterfaceStyle = .dark
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            store.save(.default)
            let model = PlaybackSettingsModel(store: store)
            let shared = SkipMarkerRuleControls(model: model, scope: .defaultBehavior)
            let anime = SkipMarkerRuleControls(model: model, scope: .content(.intro, .anime))
            XCTAssertEqual(shared.behaviors, [.manual, .instant, .delayed])
            XCTAssertEqual(anime.behaviors, [.useDefault, .manual, .instant, .delayed, .off])
            shared.behavior.wrappedValue = .off
            XCTAssertEqual(shared.behaviors, [.manual, .instant, .delayed, .off])
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1000)
            window.rootViewController = UIHostingController(rootView:
                NavigationStack { SkipMarkerSettingsView(model: model) }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await settle(window)
            shared.behavior.wrappedValue = .instant
            try await settle(window)
            let instant = try captureText(window, name: "skip-default-instant-\(Int(width))")
            XCTAssertTrue(instant.contains("Default behavior"), instant)
            XCTAssertTrue(instant.contains("Skip instantly"), instant)
            XCTAssertNil(firstStepper(in: window))
            for category in [ContentCategory.movie, .tvShow, .anime] {
                for kind in MediaSegment.Kind.skippable {
                    XCTAssertTrue(store.load().usesDefaultSkipRule(for: kind, category: category))
                    XCTAssertEqual(store.load().skipMarkerModes(for: category).mode(for: kind), .autoInstant)
                }
            }
            shared.behavior.wrappedValue = .delayed
            try await settle(window)
            let defaultStepper = try XCTUnwrap(firstStepper(in: window))
            defaultStepper.value += defaultStepper.stepValue
            defaultStepper.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertEqual(store.load().configuredSkipDelay(), 6)
            XCTAssertEqual(store.load().skipMarkerModes(for: .anime).delay(for: .intro), 6)
            shared.behavior.wrappedValue = .instant
            anime.behavior.wrappedValue = .manual
            XCTAssertEqual(store.load().skipMarkerRules.count, 1)
            XCTAssertEqual(store.load().skipMarkerRules[.anime]?.count, 1)
            window.rootViewController = UIHostingController(rootView:
                NavigationStack { SkipMarkerContentSettingsView(model: model, kind: .intro) }
                    .environment(\.themePalette, .dark)
                    .environment(\.colorScheme, .dark)
                    .environment(\.locale, Locale(identifier: "en_US"))
            )
            try await settle(window)
            let exception = try captureText(window, name: "skip-default-anime-exception-\(Int(width))")
            for label in ["Movies", "TV Shows", "Anime", "Skip instantly (default)", "Show skip button"] {
                XCTAssertTrue(exception.contains(label), exception)
            }
            XCTAssertFalse(exception.contains("Default:"), exception)
            XCTAssertFalse(exception.contains("Use default"), exception)
            XCTAssertNil(firstStepper(in: window))
            shared.behavior.wrappedValue = .delayed
            try await settle(window)
            XCTAssertEqual(model.settings.configuredSkipDelay(), 5)
            XCTAssertEqual(anime.behavior.wrappedValue, .manual)
            XCTAssertEqual(store.load().skipMarkerModes(for: .movie).delay(for: .intro), 5)
            XCTAssertNil(firstStepper(in: window), "Inherited timing is edited only on the default page")
            anime.behavior.wrappedValue = .useDefault
            try await settle(window)
            let inherited = try captureText(window, name: "skip-default-inherited-\(Int(width))")
            XCTAssertTrue(inherited.contains("Skip after 5 seconds (default)"), inherited)
            XCTAssertFalse(inherited.contains("Show skip button"), inherited)
            XCTAssertTrue(store.load().skipMarkerRules.isEmpty)
            XCTAssertEqual(store.load().skipMarkerModes(for: .anime).delay(for: .intro), 5)
            anime.behavior.wrappedValue = .instant
            XCTAssertEqual(store.load().skipMarkerModes(for: .anime).mode(for: .intro), .autoInstant)
            anime.behavior.wrappedValue = .delayed
            try await settle(window)
            let stepper = try XCTUnwrap(firstStepper(in: window))
            stepper.value += stepper.stepValue
            stepper.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertEqual(store.load().skipMarkerModes(for: .anime).delay(for: .intro), 6)
            XCTAssertEqual(store.load().skipMarkerModes(for: .movie).delay(for: .intro), 5)
            anime.behavior.wrappedValue = .useDefault
            shared.behavior.wrappedValue = .instant
            try await settle(window)
            XCTAssertNil(firstStepper(in: window))
            XCTAssertEqual(anime.behavior.wrappedValue, .useDefault)
            XCTAssertEqual(store.load().skipMarkerModes(for: .anime).mode(for: .intro), .autoInstant)
            XCTAssertEqual(PlaybackSettingsStore(defaults: defaults).load(), .default)
        }
    }

    private func firstStepper(in view: UIView) -> UIStepper? {
        if let stepper = view as? UIStepper { return stepper }
        return view.subviews.lazy.compactMap { self.firstStepper(in: $0) }.first
    }

    private func skipMarkerPageText(in window: UIWindow, name: String) async throws -> String {
        func list(in view: UIView) -> UICollectionView? {
            if let list = view as? UICollectionView { return list }
            return view.subviews.lazy.compactMap { list(in: $0) }.first
        }
        let scroll = try XCTUnwrap(list(in: window))
        let top = -scroll.adjustedContentInset.top
        var text = ""
        var offset = top
        for index in 0..<10 {
            let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
            scroll.setContentOffset(CGPoint(x: 0, y: min(offset, bottom)), animated: false)
            try await settle(window)
            text += " " + (try captureText(window, name: "\(name)-\(index)"))
            if offset >= bottom { break }
            offset += scroll.bounds.height / 2
        }
        return text
    }

    func testBufferControlsShowIndependentDeviceSelectionsAtPhoneAndTabletWidths() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "BufferSettingsHosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        for width: CGFloat in [390, 834] {
            PlaybackReadAheadStore(defaults: defaults).save(.automatic)
            LivePlaybackBufferStore(defaults: defaults).save(.automatic)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
            window.rootViewController = UIHostingController(rootView:
                List {
                    SettingsSectionGroup("Video") {
                        PlaybackReadAheadControl(defaults: defaults)
                        LivePlaybackBufferControl(defaults: defaults)
                    }
                    .connectedCard(first: false, last: true)
                }
                .environment(\.themePalette, .dark)
                .environment(\.locale, Locale(identifier: "en_US"))
            )
            window.makeKeyAndVisible()
            try await settle(window)
            let initial = try captureText(window, name: "automatic-buffers-\(Int(width))")
            XCTAssertTrue(initial.contains("Video buffer"), initial)
            XCTAssertTrue(initial.contains("Live TV buffer"), initial)
            XCTAssertTrue(initial.contains("Automatic"), initial)
            PlaybackReadAheadStore(defaults: defaults).save(.oneMinute)
            LivePlaybackBufferStore(defaults: defaults).save(.thirtySeconds)
            try await settle(window)
            let selected = try captureText(window, name: "selected-buffers-\(Int(width))")
            XCTAssertTrue(selected.contains("1 minute"), selected)
            XCTAssertTrue(selected.contains("30 seconds"), selected)
        }
    }

    func testAdvancedPlaybackOmitsRetiredConversionControlsOnPhoneAndTablet() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let suite = "FELSettingsHosted-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
            defaults.removePersistentDomain(forName: suite)
        }
        let external = ExternalPlayerSettingsModel(defaults: defaults)
        for width: CGFloat in [390, 834] {
            for scheme: ColorScheme in [.light, .dark] {
                window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
                window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
                window.rootViewController = UIHostingController(rootView: NavigationStack {
                    PlaybackAdvancedSettingsView(model: external)
                }
                .environment(\.colorScheme, scheme)
                .environment(\.themePalette, scheme == .dark ? .dark : .light)
                .environment(\.locale, Locale(identifier: "en_US")))
                window.makeKeyAndVisible()
                try await settle(window)
                let switches = listedSwitches(in: window)
                XCTAssertTrue(switches.isEmpty)
                let text = try captureText(
                    window, name: "advanced-settings-\(Int(width))-\(scheme)"
                )
                XCTAssertTrue(text.contains("External player"), text)
                for label in ["FEL", "experimental", "May impact performance.", "Disables spatial audio."] {
                    XCTAssertFalse(text.contains(label), text)
                }
                XCTAssertFalse(text.contains("Dolby Atmos"), text)
                XCTAssertFalse(text.contains("Rendering layout"), text)
                XCTAssertFalse(text.contains("DTS:X"), text)
                XCTAssertFalse(text.contains("height channel support"), text)
                XCTAssertEqual(external.settings.player, .builtIn)
            }
        }
    }

    func testSubtitleDestinationsKeepNativeGreenSwitchesAndLiveBindings() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            for scheme: ColorScheme in [.light, .dark] {
                for page in SubtitlePage.allCases {
                    let controls = PlayerControlsModel()
                    var style = SubtitleStyle.default
                    style.usesSourcePosition = true
                    style.usesSourceColors = true
                    style.usesSourceEmphasis = true
                    style.border.isEnabled = true
                    style.background.isEnabled = true
                    style.secondary = .init()
                    style.secondary?.differentiate = true
                    controls.subtitleStyle = style
                    let preview = Model()
                    preview.isOn = true
                    var writes = 0
                    let context = SubtitleStyleEditingContext(
                        controls: controls,
                        style: Binding(
                            get: { controls.subtitleStyle },
                            set: { controls.subtitleStyle = $0; writes += 1 }
                        ),
                        secondaryPreview: preview.binding
                    )
                    window.frame = CGRect(x: 0, y: 0, width: width, height: 1100)
                    window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
                    window.rootViewController = UIHostingController(rootView: NavigationStack {
                        subtitleDestination(page, context: context)
                    }
                    .environment(\.colorScheme, scheme)
                    .tint(scheme == .dark ? .white : .black))
                    window.makeKeyAndVisible()
                    try await settle(window)
                    let switches = listedSwitches(in: window).sorted {
                        $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
                    }
                    XCTAssertEqual(switches.count, page.switchCount, "\(page), width=\(width), scheme=\(scheme)")
                    for control in switches {
                        XCTAssertTrue(control.isOn)
                        XCTAssertNil(control.thumbTintColor)
                        try assertGreenOnState(control, in: window)
                    }
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    let attachment = XCTAttachment(image: image)
                    attachment.name = "subtitle-switches-\(page)-\(Int(width))-\(scheme)"
                    attachment.lifetime = .keepAlways
                    add(attachment)

                    let first = try XCTUnwrap(switches.first)
                    first.setOn(false, animated: false)
                    first.sendActions(for: .valueChanged)
                    try await settle(window)
                    switch page {
                    case .fileFormatting: XCTAssertFalse(controls.subtitleStyle.usesSourcePosition)
                    case .outline: XCTAssertFalse(controls.subtitleStyle.border.isEnabled)
                    case .background: XCTAssertFalse(controls.subtitleStyle.background.isEnabled)
                    case .dual: XCTAssertFalse(preview.isOn)
                    }
                    XCTAssertEqual(writes, page == .dual ? 0 : 1)
                    XCTAssertEqual(preview.writes, page == .dual ? 1 : 0)
                }
            }
        }
    }

    private enum SubtitlePage: CaseIterable {
        case fileFormatting, outline, background, dual

        var switchCount: Int {
            switch self {
            case .fileFormatting: 3
            case .outline, .background: 1
            case .dual: 2
            }
        }
    }

    @ViewBuilder
    private func subtitleDestination(
        _ page: SubtitlePage, context: SubtitleStyleEditingContext
    ) -> some View {
        switch page {
        case .fileFormatting: MobileSubtitleFileFormattingView(viewModel: context)
        case .outline: MobileSubtitleShadowOutlineView(viewModel: context)
        case .background: MobileSubtitleBackgroundView(viewModel: context)
        case .dual: MobileSubtitleDualView(viewModel: context)
        }
    }

    func testProfileAndEveryoneAutomaticSignInShareOneNativeBinding() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let model = Model()
        var appearanceOpens = 0
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for profilePage in [true, false, true] {
            window.rootViewController = UIHostingController(rootView: SettingsPageList {
                if profilePage {
                    ProfileActionsList(
                        profile: .init(id: "native-signin", name: "Sample", avatarSymbol: "person.fill"),
                        syncEnabled: false, hasParentalPIN: false, restrictedActionsSealed: false,
                        groupsActions: true,
                        automaticSignIn: AutomaticSignInSettings(isEnabled: model.binding),
                        onEditAppearance: { appearanceOpens += 1 },
                        onSetLock: { _ in }, onSetKids: { _ in }, onDelete: {}
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    SettingsSectionGroup {
                        AutomaticSignInToggle(settings: AutomaticSignInSettings(isEnabled: model.binding))
                    }
                }
            })
            window.makeKeyAndVisible()
            try await settle(window)
            let controls = listedSwitches(in: window)
            XCTAssertEqual(controls.count, 1)
            let control = try XCTUnwrap(controls.first)
            XCTAssertEqual(control.isOn, model.isOn, "Both entry points must reflect the same live preference.")
            let next = !model.isOn
            let writes = model.writes
            control.setOn(next, animated: false)
            control.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertEqual(model.isOn, next)
            XCTAssertEqual(model.writes, writes + 1)
            XCTAssertEqual(appearanceOpens, 0, "A sibling action must not own the switch's native cell.")
        }
    }

    func testHeroRootUsesInlineControlsAndShowsPageStatesAtPhoneAndTabletWidths() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let suite = "HeroPageStates-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let music = ThemeMusicSettingsModel(store: ThemeMusicSettingsStore(defaults: defaults))
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
            let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
            hero.settings.autoAdvance = false
            hero.settings.showsRatings = false
            background.settings.homeTrailerEnabled = false
            background.settings.detailMode = .off
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                SettingsPageList {
                    HeroSettingsControls(libraries: [], accounts: [])
                }
                .navigationTitle("Home")
            }
            .environment(hero)
            .environment(background)
            .environment(music)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .dark))
            window.makeKeyAndVisible()
            try await settle(window)
            let root = try await captureScrollableText(window, name: "hero-root-mobile-\(Int(width))")
            for label in ["Hero content sources", "Items to show",
                          "Advance automatically", "Ratings", "Off", "Trailers"] {
                XCTAssertTrue(root.contains(label), root)
            }
            for label in ["Hide watched content", "Appearance", "Rotation", "Titles shown in hero", "Show ratings", "Seconds per item",
                          "Play trailer behind the hero", "Start muted"] {
                XCTAssertFalse(root.contains(label), root)
            }
            let list = try XCTUnwrap(settingsList(in: window))
            let originalOffset = list.contentOffset
            // The wider preview can put the two switches in different List viewports.
            var switchRows = [IndexPath: [Bool]]()
            let bottom = max(originalOffset.y, list.contentSize.height - list.bounds.height + list.adjustedContentInset.bottom)
            for offset in [originalOffset.y, bottom] {
                list.setContentOffset(CGPoint(x: originalOffset.x, y: offset), animated: false)
                try await settle(window)
                for cell in list.visibleCells {
                    if let path = list.indexPath(for: cell) {
                        switchRows[path] = switches(in: cell).map(\.isOn)
                    }
                }
            }
            XCTAssertEqual(switchRows.values.flatMap { $0 }.sorted { !$0 && $1 }, [false, true],
                           "Only enable and automatic changes are switches on the root.")
            let automaticPath = try XCTUnwrap(switchRows.first { $0.value.contains(false) }?.key)
            list.scrollToItem(at: automaticPath, at: .centeredVertically, animated: false)
            try await settle(window)
            let automaticCell = try XCTUnwrap(list.cellForItem(at: automaticPath))
            let automatic = try XCTUnwrap(switches(in: automaticCell).first { !$0.isOn })
            automatic.setOn(true, animated: false)
            automatic.sendActions(for: .valueChanged)
            list.setContentOffset(originalOffset, animated: false)
            try await settle(window)
            XCTAssertTrue(hero.settings.autoAdvance)
            let advanced = try await captureScrollableText(window, name: "hero-automatic-mobile-\(Int(width))")
            XCTAssertTrue(advanced.contains("Seconds per item"), advanced)
            XCTAssertFalse(advanced.localizedCaseInsensitiveContains("Automatic changes"), advanced)

            hero.settings.showsRatings = true
            background.settings.homeTrailerEnabled = true
            try await settle(window)
            let expanded = try await captureScrollableText(window, name: "hero-expanded-mobile-\(Int(width))")
            XCTAssertFalse(expanded.contains("Start muted"), expanded)
            XCTAssertTrue(expanded.contains("On"), expanded)
            XCTAssertFalse(expanded.contains("Show ratings"), expanded)
            XCTAssertFalse(expanded.contains("Show Common Sense age"), expanded)

            let enable = try XCTUnwrap(listedSwitches(in: window).min {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            })
            enable.setOn(false, animated: false)
            enable.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertFalse(hero.settings.isEnabled)
            XCTAssertEqual(listedSwitches(in: window).count, 1)
            XCTAssertTrue(hero.settings.autoAdvance)
            XCTAssertTrue(hero.settings.showsRatings)
            XCTAssertTrue(background.settings.homeTrailerEnabled)

            window.rootViewController = UIHostingController(rootView: NavigationStack {
                HeroSettingsScreen(page: .ratings, libraries: [], accounts: [])
            }
            .environment(hero)
            .environment(background)
            .environment(music)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .dark))
            try await settle(window)
            XCTAssertEqual(listedSwitches(in: window).count, 2)
            let ratings = try captureText(window, name: "hero-ratings-mobile-\(Int(width))")
            XCTAssertTrue(ratings.contains("Show ratings"), ratings)
            XCTAssertTrue(ratings.contains("Show Common Sense age"), ratings)
            XCTAssertTrue(ratings.contains("Rating sources"), ratings)
            XCTAssertFalse(ratings.contains("Shows fewer when fewer ratings are available"), ratings)
            let showRatings = try XCTUnwrap(listedSwitches(in: window).min {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            })
            showRatings.setOn(false, animated: false)
            showRatings.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertFalse(hero.settings.showsRatings)
            XCTAssertEqual(listedSwitches(in: window).count, 1)

            window.rootViewController = UIHostingController(rootView: NavigationStack {
                HeroSettingsScreen(page: .trailers, libraries: [], accounts: [])
            }
            .environment(hero)
            .environment(background)
            .environment(music)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .dark))
            try await settle(window)
            XCTAssertEqual(switches(in: window).count, 2)
            let trailers = try captureText(window, name: "hero-trailers-mobile-\(Int(width))")
            XCTAssertTrue(trailers.contains("Autoplay in Home hero"), trailers)
            XCTAssertTrue(trailers.contains("Start muted"), trailers)
            let playTrailer = try XCTUnwrap(switches(in: window).min {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            })
            playTrailer.setOn(false, animated: false)
            playTrailer.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertFalse(background.settings.homeTrailerEnabled)
            XCTAssertEqual(switches(in: window).count, 1)
        }
    }

    private struct SearchLandingProbe: View {
        @Environment(SettingsSearchRequest.self) private var request: SettingsSearchRequest?
        let model: Model

        var body: some View {
            Color.clear.onAppear { model.searchRequest = request }
        }
    }

    func testSearchScrollsThePageForARowInANonScrollingList() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let model = Model()
        var target = CGRect.zero
        let page = SettingsPageScroll {
            List {
                ForEach(0..<16) { index in
                    Text(verbatim: "Source \(index)")
                }
                Text(verbatim: "Final source")
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { target = $0 }
                    .settingsSearchAnchor("final-source", clearListRowBackground: true)
            }
            .environment(\.defaultMinListRowHeight, 52)
            .listRowSpacing(0)
            .scrollDisabled(true)
            .frame(height: 17 * 52)
        }
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 480)
        window.rootViewController = UIHostingController(rootView: page)
        window.makeKeyAndVisible()
        try await settle(window)
        XCTAssertGreaterThan(target.minY, window.bounds.maxY)
        window.rootViewController = UIHostingController(rootView: SettingsSearchLanding(targetID: "final-source") {
            page.background { SearchLandingProbe(model: model) }
        })
        let deadline = ContinuousClock.now + .seconds(5)
        while model.searchRequest?.revealed != true, ContinuousClock.now < deadline {
            try await settle(window)
        }
        XCTAssertEqual(model.searchRequest?.revealed, true)
        XCTAssertFalse(target.isEmpty)
        XCTAssertTrue(window.bounds.contains(target), "Offscreen search landing: \(target)")
    }

    func testSubtitleSearchRevealsOffscreenNativeFormRowsWithoutEditing() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            for (target, title) in [("style-opacity", "Overall Opacity"), ("style-hdr", "HDR Brightness")] {
                let controls = PlayerControlsModel()
                controls.subtitlesRenderHDR = true
                let original = controls.subtitleStyle
                var writes = 0
                let context = SubtitleStyleEditingContext(
                    controls: controls,
                    style: Binding(
                        get: { controls.subtitleStyle },
                        set: { controls.subtitleStyle = $0; writes += 1 }
                    ),
                    secondaryPreview: .constant(false)
                )
                window.frame = CGRect(x: 0, y: 0, width: width, height: 480)
                window.rootViewController = UIHostingController(rootView: NavigationStack {
                    MobileSubtitleStyleEditor(viewModel: context)
                }.environment(\.locale, Locale(identifier: "en_US")))
                window.makeKeyAndVisible()
                try await settle(window)
                let before = try captureText(window, name: "subtitle-before-search-\(target)-\(Int(width))")
                XCTAssertFalse(before.contains(title), "The regression target must start outside the viewport.")

                let model = Model()
                window.rootViewController = UIHostingController(rootView: NavigationStack {
                    SettingsSearchLanding(targetID: target) {
                        MobileSubtitleStyleEditor(viewModel: context)
                            .background { SearchLandingProbe(model: model) }
                    }
                }.environment(\.locale, Locale(identifier: "en_US")))
                let deadline = ContinuousClock.now + .seconds(5)
                while model.searchRequest?.revealed != true, ContinuousClock.now < deadline {
                    try await settle(window)
                }
                XCTAssertEqual(model.searchRequest?.revealed, true, target)
                let after = try captureText(window, name: "subtitle-search-\(target)-\(Int(width))")
                XCTAssertTrue(after.contains(title), after)
                XCTAssertEqual(controls.subtitleStyle, original)
                XCTAssertEqual(writes, 0)
            }
        }
    }

    func testHeroSourceSearchRevealsAndHighlightsOffscreenGroups() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        func capture() -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
        }
        func pixels(_ image: UIImage) throws -> [UInt8] {
            let cgImage = try XCTUnwrap(image.cgImage)
            var bytes = [UInt8](repeating: 0, count: cgImage.width * cgImage.height * 4)
            let context = try XCTUnwrap(CGContext(
                data: &bytes, width: cgImage.width, height: cgImage.height, bitsPerComponent: 8,
                bytesPerRow: cgImage.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
            return bytes
        }
        for width: CGFloat in [390, 834] {
            for (target, enabled) in [
                ("hero-source-collection", false), ("hero-source-collection", true),
                ("hero-choose-collections", false), ("hero-source-featured", true)
            ] {
                let model = Model()
                let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
                let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
                hero.settings.sources = HeroSourceKind.allCases
                hero.settings.setEnabled(.collection, enabled: enabled)
                let original = hero.settings
                window.frame = CGRect(x: 0, y: 0, width: width, height: 360)
                window.rootViewController = UIHostingController(rootView: NavigationStack {
                    SettingsSearchLanding(targetID: target) {
                        HeroSettingsScreen(page: .titles, libraries: [], accounts: [])
                            .background { SearchLandingProbe(model: model) }
                    }
                }
                .environment(hero)
                .environment(background)
                .environment(\.themePalette, .dark)
                .environment(\.colorScheme, .dark)
                .environment(\.gradientBackgroundsEnabled, false)
                .environment(\.scenePhase, .active)
                .environment(\._accessibilityReduceMotion, false))
                window.makeKeyAndVisible()
                let deadline = ContinuousClock.now + .seconds(5)
                while model.searchRequest?.revealed != true, ContinuousClock.now < deadline {
                    try await settle(window)
                }
                XCTAssertEqual(model.searchRequest?.revealed, true,
                               "\(target) must reveal even when its group starts below the viewport.")
                try await Task.sleep(for: .milliseconds(700))
                let highlighted = capture()
                let attachment = XCTAttachment(image: highlighted)
                attachment.name = "\(target) search width=\(Int(width)) collectionsEnabled=\(enabled)"
                attachment.lifetime = .keepAlways
                add(attachment)
                try await Task.sleep(for: .seconds(SettingsSearchGlowMotion.lifetime + 0.2))
                let before = try pixels(highlighted)
                let after = try pixels(capture())
                let changed = stride(from: 0, to: before.count, by: 4).filter {
                    Int(before[$0]) - Int(after[$0]) > 10
                }.count
                XCTAssertGreaterThan(changed, 1000, "The revealed row must visibly highlight, not merely scroll.")
                XCTAssertEqual(hero.settings, original, "Search must not enable Collections or change its selections.")
            }
        }
    }

    func testHeroSourceGroupsUseSharedInsetsAndKeepControlsIndependent() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
            let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
            hero.settings.sources = [.randomFromLibrary, .collection, .featured]
            hero.settings.setEnabled(.featured, enabled: true)
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                HeroSettingsScreen(page: .titles, libraries: [], accounts: [])
            }
            .environment(hero)
            .environment(background)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.colorScheme, .dark)
            .tint(.white))
            window.makeKeyAndVisible()
            try await settle(window)
            let sourceText = try captureText(window, name: "hero-sources-mobile-\(Int(width))")
            for title in ["Random from Library", "Choose libraries", "Choose collections", "Discovery providers"] {
                XCTAssertTrue(sourceText.contains(title), sourceText)
            }
            let switches = listedSwitches(in: window).sorted {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            }
            XCTAssertEqual(switches.count, 6)
            for control in switches where control.isOn {
                try assertGreenOnState(control, in: window)
            }
            let random = try XCTUnwrap(switches.indices.contains(2) ? switches[2] : nil)
            let sourceTrailing = random.convert(random.bounds, to: window).maxX
            random.setOn(false, animated: false)
            random.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertFalse(hero.settings.sources.contains(.randomFromLibrary))
            XCTAssertTrue(hero.settings.sources.contains(.collection))
            XCTAssertTrue(hero.settings.sources.contains(.featured))
            let collapsed = try captureText(window, name: "hero-sources-collapsed-mobile-\(Int(width))")
            XCTAssertFalse(collapsed.contains("Choose libraries"), collapsed)
            XCTAssertTrue(collapsed.contains("Choose collections"), collapsed)
            XCTAssertTrue(collapsed.contains("Discovery providers"), collapsed)

            window.rootViewController = UIHostingController(rootView: NavigationStack {
                SettingsPageList {
                    SettingsSectionGroup {
                        Toggle("Random from Library", isOn: .constant(true))
                    }
                }
            }
            .environment(\.colorScheme, .dark))
            try await settle(window)
            let reference = try XCTUnwrap(listedSwitches(in: window).first)
            XCTAssertEqual(sourceTrailing, reference.convert(reference.bounds, to: window).maxX, accuracy: 1,
                           "Hero sources must use the same content inset as a standard Settings group.")
        }
    }

    func testDiscoverySwitchFollowsSeerrUntilExplicitlyChanged() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            let connection = Model()
            let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
            hero.setSeerrConnection { connection.isOn }
            let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1600)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                HeroSettingsScreen(page: .titles, libraries: [], accounts: [])
            }
            .environment(hero)
            .environment(background))
            window.makeKeyAndVisible()
            try await settle(window)
            func discoverySwitch() throws -> UISwitch {
                try XCTUnwrap(listedSwitches(in: window).max {
                    $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
                })
            }
            XCTAssertFalse(try discoverySwitch().isOn)
            connection.isOn = true
            try await settle(window)
            let control = try discoverySwitch()
            XCTAssertTrue(control.isOn)
            XCTAssertTrue(hero.settings.discoveryFollowsSeerr)
            control.setOn(false, animated: false)
            control.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertFalse(hero.settings.discoveryFollowsSeerr)
            connection.isOn = false
            try await settle(window)
            connection.isOn = true
            try await settle(window)
            XCTAssertFalse(try discoverySwitch().isOn)

            connection.isOn = false
            try await settle(window)
            let enable = try discoverySwitch()
            enable.setOn(true, animated: false)
            enable.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertTrue(hero.effectiveSettings.isEnabled(.featured))
            XCTAssertTrue(try discoverySwitch().isOn)
        }
    }

    func testHeroSubpagesUseNativeSwitchesAndLiveKidsPolicyAtPhoneAndTabletWidths() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            let hero = HeroSettingsModel(store: InMemoryHeroSettingsStore())
            let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore())
            window.frame = CGRect(x: 0, y: 0, width: width, height: 1200)
            window.rootViewController = UIHostingController(rootView: NavigationStack {
                HeroSettingsScreen(page: .discovery, libraries: [], accounts: [])
            }
            .environment(hero)
            .environment(background)
            .environment(\.colorScheme, .dark))
            window.makeKeyAndVisible()
            try await settle(window)
            XCTAssertEqual(listedSwitches(in: window).count, 5, "Attribution plus four providers use native switches.")
            let labels = try XCTUnwrap(listedSwitches(in: window).min {
                $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY
            })
            labels.setOn(true, animated: false)
            labels.sendActions(for: .valueChanged)
            try await settle(window)
            XCTAssertTrue(hero.settings.showsDiscoverySources)
            XCTAssertEqual(hero.settings.discoverySources, HeroDiscoverySource.defaultSelection)
            hero.setDiscoveryPolicy { false }
            let deadline = ContinuousClock.now + .seconds(2)
            repeat {
                try await settle(window)
            } while !listedSwitches(in: window).isEmpty && ContinuousClock.now < deadline
            let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            })
            attachment.name = "kids-discovery-mobile-\(Int(width))"
            attachment.lifetime = .keepAlways
            add(attachment)
            XCTAssertTrue(listedSwitches(in: window).isEmpty, "An open Discovery page must lose its controls in Kids mode.")
            XCTAssertTrue(hero.settings.showsDiscoverySources, "Restricting Discovery must not erase saved preferences.")
            XCTAssertFalse(hero.effectiveSettings.showsDiscoverySources)
        }
    }

    private func verifyNativeSwitch(grouped: Bool) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        for width: CGFloat in [390, 834] {
            for direction: LayoutDirection in [.leftToRight, .rightToLeft] {
                for scheme: ColorScheme in [.light, .dark] {
                    let model = Model()
                    window.frame = CGRect(x: 0, y: 0, width: width, height: 1100)
                    window.rootViewController = UIHostingController(rootView:
                        Fixture(model: model, grouped: grouped)
                            .environment(\.layoutDirection, direction)
                            .environment(\.colorScheme, scheme)
                            .environment(\.dynamicTypeSize, .accessibility1)
                            .tint(scheme == .dark ? .white : .black)
                    )
                    window.makeKeyAndVisible()
                    try await settle(window)
                    let controls = switches(in: window)
                    XCTAssertEqual(controls.count, 1, "Use one UISwitch, not a drawn button or nested toggles.")
                    let control = try XCTUnwrap(controls.first)
                    XCTAssertFalse(control.isOn)
                    XCTAssertTrue(control.isEnabled)
                    XCTAssertNil(control.thumbTintColor, "The system must own the knob's appearance.")
                    if let tint = control.onTintColor?.resolvedColor(with: control.traitCollection) {
                        var red: CGFloat = 0
                        var green: CGFloat = 0
                        var blue: CGFloat = 0
                        var alpha: CGFloat = 0
                        XCTAssertTrue(tint.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
                        XCTAssertGreaterThan(green, red, "Use the system switch tint, not the page's monochrome accent.")
                    }
                    XCTAssertGreaterThan(control.bounds.width, 0)

                    control.setOn(true, animated: false)
                    control.sendActions(for: .valueChanged)
                    try await settle(window)
                    XCTAssertTrue(model.isOn)
                    XCTAssertEqual(model.writes, 1, "A switch activation must write its binding exactly once.")
                    try assertGreenOnState(control, in: window)

                    model.isOn = false
                    model.isDisabled = true
                    try await settle(window)
                    let updated = try XCTUnwrap(switches(in: window).first)
                    XCTAssertFalse(updated.isOn, "External setting changes must reach the native control.")
                    XCTAssertFalse(updated.isEnabled)
                    XCTAssertEqual(model.writes, 1, "Rendering or disabling must not mutate the setting.")
                }
            }
        }
    }

    private struct Fixture: View {
        let model: Model
        let grouped: Bool

        var body: some View {
            SettingsPageList {
                if grouped {
                    SettingsSectionGroup {
                        Toggle("Native preference", isOn: model.binding)
                            .disabled(model.isDisabled)
                        if model.isOn {
                            Text("Additional settings")
                        }
                        Button("Separate action") {}
                    }
                } else {
                    Toggle("Native preference", isOn: model.binding)
                        .toggleStyle(SettingsSwitchToggleStyle())
                        .disabled(model.isDisabled)
                }
            }
        }
    }

    private func settle(_ window: UIWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
    }

    private func assertGreenOnState(
        _ control: UISwitch, in window: UIWindow,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let bounds = control.convert(control.bounds, to: window)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { context in
            context.cgContext.translateBy(x: -bounds.minX, y: -bounds.minY)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let cgImage = try XCTUnwrap(image.cgImage, file: file, line: line)
        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), file: file, line: line)
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let greenPixels = stride(from: 0, to: pixels.count, by: 4).filter {
            Int(pixels[$0 + 1]) > Int(pixels[$0]) + 35
                && Int(pixels[$0 + 1]) > Int(pixels[$0 + 2]) + 20
        }.count
        XCTAssertGreaterThan(
            Double(greenPixels) / Double(width * height), 0.08,
            "An enabled native switch must visibly remain green under the page's monochrome tint.",
            file: file, line: line
        )
    }

    private func switches(in view: UIView) -> [UISwitch] {
        (view as? UISwitch).map { [$0] } ?? view.subviews.flatMap { switches(in: $0) }
    }

    private func listedSwitches(in view: UIView) -> [UISwitch] {
        if let list = view as? UICollectionView {
            // List retains deleted rows in its reuse pool, outside the presented cells.
            return list.visibleCells.flatMap { switches(in: $0) }
        }
        return view.subviews.flatMap { listedSwitches(in: $0) }
    }

    private func captureText(_ window: UIWindow, name: String, technicalWords: [String] = []) throws -> String {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        let cgImage = try XCTUnwrap(image.cgImage)
        func recognizedLines(in image: CGImage) throws -> [String] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.customWords = technicalWords
            try VNImageRequestHandler(cgImage: image).perform([request])
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        }
        var lines = try recognizedLines(in: cgImage)
        // Wide native rows can lose their trailing values when Vision downsamples the whole page.
        for y in stride(from: 0, to: cgImage.height, by: 1000) {
            for x in stride(from: 0, to: cgImage.width, by: 600) {
                let tile = try XCTUnwrap(cgImage.cropping(to: CGRect(
                    x: x, y: y, width: min(1200, cgImage.width - x), height: min(1200, cgImage.height - y)
                )))
                lines += try recognizedLines(in: tile)
            }
        }
        return lines.joined(separator: " ")
    }

    private func settingsList(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        return view.subviews.lazy.compactMap { self.settingsList(in: $0) }.first
    }

    private func captureScrollableText(_ window: UIWindow, name: String) async throws -> String {
        let scroll = try XCTUnwrap(settingsList(in: window))
        let original = scroll.contentOffset
        let top = try captureText(window, name: "\(name)-top")
        scroll.setContentOffset(CGPoint(
            x: original.x,
            y: max(-scroll.adjustedContentInset.top,
                   scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        ), animated: false)
        try await settle(window)
        let bottom = try captureText(window, name: "\(name)-bottom")
        scroll.setContentOffset(original, animated: false)
        try await settle(window)
        return top + " " + bottom
    }
}
#endif
