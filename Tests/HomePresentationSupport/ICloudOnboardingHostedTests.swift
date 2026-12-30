import CoreUI
import CoreModels
import FeatureSettings
import SwiftUI
import UIKit
import Vision
import XCTest

#if os(iOS)
@MainActor
func hostedAccessibilityLabels(in window: UIWindow) -> [String] {
    var visited = Set<ObjectIdentifier>()
    var labels: [String] = []
    func visit(_ node: NSObject) {
        guard visited.insert(ObjectIdentifier(node)).inserted, !node.accessibilityElementsHidden else { return }
        if let view = node as? UIView, view.isHidden || view.alpha == 0 { return }
        if let label = node.accessibilityLabel, !label.isEmpty { labels.append(label) }
        if let elements = node.accessibilityElements ?? node.automationElements, !elements.isEmpty {
            for case let child as NSObject in elements { visit(child) }
        } else {
            let count = node.accessibilityElementCount()
            if count > 0, count != NSNotFound {
                for index in 0..<count {
                    if let child = node.accessibilityElement(at: index) as? NSObject { visit(child) }
                }
            }
        }
        if let view = node as? UIView {
            for child in view.subviews { visit(child) }
        }
    }
    visit(window)
    return labels
}
#endif

@MainActor
final class ICloudOnboardingHostedTests: XCTestCase {
    func testChoicesRenderInBothThemesAndPrimaryReceivesTVFocus() async throws {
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
        restorationActivity: InitialSetupRestorationActivity = .liveTVSources,
        checksRestorationChoices: Bool = false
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
                    ICloudOnboardingView { choices.append($0) }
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
        case nil: "Enable iCloud Sync"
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
        func recognizedText() throws -> [VNRecognizedTextObservation] {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(image.cgImage)).perform([request])
            return request.results ?? []
        }
        #if os(tvOS)
        let observations = try recognizedText()
        let strings = observations.compactMap { $0.topCandidates(1).first?.string }
        #else
        let strings = if checksRestorationChoices {
            hostedAccessibilityLabels(in: window)
        } else {
            try recognizedText().compactMap { $0.topCandidates(1).first?.string }
        }
        #endif
        let text = strings.joined(separator: " ")
        let labels: [String]
        if let restorationPhase {
            labels = switch restorationPhase {
            case .unavailable: ["Couldn't restore your setup", "Retry", "Set up manually", "iCloud Sync stays on"]
            case .slow: ["Restoring setup from iCloud", "Taking longer than expected", "Set up manually", "iCloud Sync stays on"]
            case .restoring: ["Restoring setup from iCloud"]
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
                case .checkingICloud: "Checking iCloud"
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
            labels = ["iCloud Sync", "Enable iCloud Sync", "Not now", "Settings"]
        }
        for label in labels {
            XCTAssertTrue(text.contains(label), "Missing \(label): \(text)")
        }
        XCTAssertTrue(choices.isEmpty, "Rendering/default focus must never accept iCloud for the user.")
        #if os(tvOS)
        guard let expectedFocus else { return }
        let button = try XCTUnwrap(observations.first {
            $0.topCandidates(1).first?.string == expectedFocus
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
                  ["Retry", "Set up manually", "Enable iCloud Sync", "Not now"].contains(label),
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
                                     scheme: scheme, restorationPhase: phase, checksRestorationChoices: true)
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
