import CoreUI
import CoreModels
import FeatureSettings
import SwiftUI
import UIKit
import Vision
import XCTest

@MainActor
final class ICloudOnboardingHostedTests: XCTestCase {
    func testSetupOptionsRenderInBothThemesAndSyncReceivesTVFocus() async throws {
        #if os(tvOS)
        let sizes: [(CGFloat, CGFloat, DynamicTypeSize)] = [(1920, 1080, .large)]
        #else
        let sizes: [(CGFloat, CGFloat, DynamicTypeSize)] = [
            (393, 852, .large), (393, 852, .accessibility1), (1024, 1366, .large)
        ]
        #endif
        for scheme in [ColorScheme.dark, .light] {
            for (width, height, typeSize) in sizes {
                try await render(width: width, height: height, typeSize: typeSize, scheme: scheme)
            }
        }
    }

    private func render(
        width: CGFloat, height: CGFloat, typeSize: DynamicTypeSize, scheme: ColorScheme,
        restorationPhase: InitialSetupRestorationPhase? = nil,
        restorationActivity: InitialSetupRestorationActivity = .liveTVSources
    ) async throws {
        try await waitUntil {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        var choices: [Bool] = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        window.rootViewController = UIHostingController(rootView:
            Group {
                if let restorationPhase {
                    ICloudRestorationView(
                        phase: restorationPhase,
                        activity: restorationActivity,
                        onRetry: { choices.append(true) },
                        onSetUpManually: { choices.append(false) }
                    )
                } else {
                    SetupOptionsView(syncEnabled: Binding(get: { true }, set: { choices.append($0) })) {
                        XCTFail("Rendering must not start a transfer")
                    }
                }
            }
                .environment(\.themePalette, scheme == .dark ? .dark : .light)
                .environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.dynamicTypeSize, typeSize)
        )
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previous?.makeKeyAndVisible()
        }
        let expectedFocus: String? = switch restorationPhase {
        case nil: "iCloud Sync"
        case .unavailable: "Retry"
        case .slow: "Set up manually"
        default: nil
        }
        #if os(tvOS)
        if expectedFocus != nil {
            try await waitUntil { UIFocusSystem(for: window)?.focusedItem != nil }
        }
        #endif
        func spinners(in view: UIView) -> [UIActivityIndicatorView] {
            (view as? UIActivityIndicatorView).map { [$0] } ?? view.subviews.flatMap(spinners)
        }
        if let restorationPhase, [.restoring, .slow, .stopping].contains(restorationPhase),
           !UIAccessibility.isReduceMotionEnabled {
            try await waitUntil { !spinners(in: window).isEmpty }
        }
        try await waitForHostedLayout(window, ignoringAnimationIn: spinners(in: window).map(\.layer))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = "iCloud-onboarding-\(Int(width))-\(typeSize)-\(scheme)-\(String(describing: restorationPhase))-\(restorationActivity)"
        attachment.lifetime = .keepAlways
        add(attachment)
        func recognizedText(_ image: CGImage) throws -> [VNRecognizedTextObservation] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.customWords = ["iCloud", "iCloud Sync"]
            try VNImageRequestHandler(cgImage: image).perform([request])
            return request.results ?? []
        }
        let bitmap = try XCTUnwrap(image.cgImage)
        let observations = try recognizedText(bitmap)
        var text = observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        #if os(iOS)
        if restorationPhase == .slow || restorationPhase == .unavailable,
           !text.contains("iCloud Sync stays on") {
            let footer = try XCTUnwrap(bitmap.cropping(to: CGRect(
                x: 0, y: bitmap.height / 2, width: bitmap.width, height: bitmap.height / 2
            )))
            text += " " + (try recognizedText(footer)).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
        }
        #endif
        let labels: [String]
        if let restorationPhase {
            labels = switch restorationPhase {
            case .unavailable: ["Couldn't restore your setup", "Retry", "Set up manually", "iCloud Sync stays on"]
            case .slow: ["Restoring setup from iCloud", "Taking longer than expected", "Set up manually", "iCloud Sync stays on"]
            case .restoring: ["Welcome back"]
            case .stopping: ["Preparing manual setup"]
            case .hidden, .checking: []
            }
            XCTAssertFalse(text.contains("Continue"))
            if restorationPhase != .slow && restorationPhase != .unavailable {
                XCTAssertFalse(text.contains("Set up manually"))
                XCTAssertFalse(text.contains("Retry"))
            }
            if restorationPhase == .checking {
                XCTAssertFalse(text.contains("Restoring setup"))
            }
            if restorationPhase == .restoring || restorationPhase == .slow {
                let expectedActivity = switch restorationActivity {
                case .checkingICloud: restorationPhase == .restoring ? "Restoring setup from iCloud" : "Checking iCloud"
                case .profilesAndSettings: "Restoring profiles and settings"
                case .servers: "Restoring servers"
                case .liveTVSources: "Restoring Live TV sources"
                case .signingInToServers: "Signing in to servers"
                }
                XCTAssertTrue(text.contains(expectedActivity), "Missing active work: \(text)")
            } else {
                XCTAssertFalse(text.contains("Restoring Live TV sources"), "Inactive screens must not announce work")
            }
        } else {
            labels = ["Setup Options", "iCloud Sync", "Receive Setup"]
            #if os(iOS)
            if typeSize.isAccessibilitySize {
                XCTAssertTrue(text.contains("across your devices"), text)
                XCTAssertTrue(text.contains("No iCloud required"), text)
            }
            #endif
        }
        for label in labels {
            XCTAssertTrue(text.contains(label), "Missing \(label): \(text)")
        }
        XCTAssertTrue(choices.isEmpty, "Rendering/default focus must never accept iCloud for the user.")
        #if os(tvOS)
        guard let expectedFocus else { return }
        let button = try XCTUnwrap(observations.first {
            $0.topCandidates(1).first?.string.contains(expectedFocus) == true
        })
        func frame(_ observation: VNRecognizedTextObservation) -> CGRect {
            CGRect(x: observation.boundingBox.minX * window.bounds.width,
                   y: (1 - observation.boundingBox.maxY) * window.bounds.height,
                   width: observation.boundingBox.width * window.bounds.width,
                   height: observation.boundingBox.height * window.bounds.height)
        }
        let focused = try XCTUnwrap(UIFocusSystem(for: window)?.focusedItem)
        var environment = focused.parentFocusEnvironment
        let focusedView = focused as? UIView
        var focusedFrame = focusedView.map { $0.convert($0.bounds, to: window) }
        while focusedFrame == nil, let current = environment {
            if let container = current.focusItemContainer {
                focusedFrame = container.coordinateSpace.convert(focused.frame, to: window)
                break
            }
            environment = current.parentFocusEnvironment
        }
        let nativeFrame = try XCTUnwrap(focusedFrame)
        XCTAssertTrue(nativeFrame.intersects(frame(button)), "\(expectedFocus) must receive initial focus.")
        for observation in observations {
            guard let label = observation.topCandidates(1).first?.string,
                  ["Retry", "Set up manually", "iCloud Sync", "Receive Setup"].contains(label),
                  label != expectedFocus else { continue }
            XCTAssertFalse(nativeFrame.intersects(frame(observation)), "\(label) must not receive initial focus.")
        }
        #endif
    }

    func testRestorationShowsManualSetupOnlyWhenSlowOrUnavailable() async throws {
        #if os(tvOS)
        let sizes: [(CGFloat, CGFloat, DynamicTypeSize)] = [(1920, 1080, .large)]
        #else
        let sizes: [(CGFloat, CGFloat, DynamicTypeSize)] = [
            (393, 852, .large), (393, 852, .accessibility1), (1024, 1366, .large)
        ]
        #endif
        for phase in [InitialSetupRestorationPhase.checking, .restoring, .slow, .unavailable, .stopping] {
            for scheme in [ColorScheme.dark, .light] {
                for (width, height, typeSize) in sizes {
                    try await render(width: width, height: height, typeSize: typeSize,
                                     scheme: scheme, restorationPhase: phase)
                }
            }
        }
    }

    func testAllActualRestorationActivitiesRender() async throws {
        #if os(tvOS)
        let size: (CGFloat, CGFloat) = (1920, 1080)
        #else
        let size: (CGFloat, CGFloat) = (393, 852)
        #endif
        for activity in [InitialSetupRestorationActivity.checkingICloud, .profilesAndSettings, .servers,
                         .liveTVSources, .signingInToServers] {
            try await render(width: size.0, height: size.1, typeSize: .large, scheme: .dark,
                             restorationPhase: .restoring, restorationActivity: activity)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }
}
