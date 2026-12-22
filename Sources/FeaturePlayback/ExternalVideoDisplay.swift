#if os(iOS)
import SwiftUI
import UIKit

@objc(PlozzExternalDisplaySceneDelegate)
public final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?

    public func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
        guard session.role == .windowExternalDisplayNonInteractive,
              let scene = scene as? UIWindowScene else { return }
        let screen = scene.screen
        if let mode = screen.preferredMode, screen.currentMode != mode {
            screen.currentMode = mode
        }
        screen.overscanCompensation = .none
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        self.window = window
        if #available(iOS 27, *) {
            ExternalVideoDisplay.shared.connect(window, owner: connectionOptions.sceneAccessoryUserInfo as? UUID)
        } else {
            ExternalVideoDisplay.shared.connect(window)
        }
    }

    public func sceneDidDisconnect(_ scene: UIScene) {
        guard let window else { return }
        ExternalVideoDisplay.shared.disconnect(window)
        self.window = nil
    }
}

/// Only the frontmost eligible player owns the non-interactive display. The
/// scene never becomes key and never creates a second playback session.
@MainActor @Observable
final class ExternalVideoDisplay {
    static let shared = ExternalVideoDisplay()
    private var windows: [(window: UIWindow, owner: UUID?)] = []
    private var players: [UUID] = []

    func connect(_ window: UIWindow, owner: UUID? = nil) {
        guard !windows.contains(where: { $0.window === window }) else { return }
        windows.append((window, owner))
    }

    func disconnect(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
        windows.removeAll { $0.window === window }
    }

    func setEligible(_ eligible: Bool, player: UUID) {
        if eligible {
            if !players.contains(player) { players.append(player) }
        } else {
            players.removeAll { $0 == player }
        }
    }

    func destination(for player: UUID) -> UIWindow? {
        if let owned = windows.first(where: { $0.owner == player }) { return owned.window }
        return players.last == player ? windows.first(where: { $0.owner == nil })?.window : nil
    }
}

extension View {
    func externalVideoDisplay(eligible: Bool, changed: @escaping @MainActor (Bool) -> Void) -> some View {
        ExternalVideoSurface(picture: self, eligible: eligible, changed: changed)
    }
}

struct ExternalVideoSurface<Picture: View>: View {
    let picture: Picture
    let eligible: Bool
    let changed: @MainActor (Bool) -> Void
    var display = ExternalVideoDisplay.shared
    @State private var player = UUID()

    var body: some View {
        let destination = eligible ? display.destination(for: player) : nil
        ZStack {
            if let destination {
                ExternalWindowContent(window: destination, picture: picture)
                    .id(ObjectIdentifier(destination))
                    .allowsHitTesting(false)
            } else {
                picture
            }
        }
        .background {
            if #available(iOS 27, *), eligible {
                ExternalDisplayRegistration(player: player)
                    .allowsHitTesting(false)
            }
        }
        .onAppear { display.setEligible(eligible, player: player) }
        .onChange(of: eligible) { _, eligible in
            display.setEligible(eligible, player: player)
        }
        .onChange(of: destination != nil) { _, active in changed(active) }
        .onDisappear {
            display.setEligible(false, player: player)
            if destination != nil { changed(false) }
        }
    }
}

// On iOS 27 the manifest alone no longer connects an external scene. Keep the
// registration in the device hierarchy even while its picture is elsewhere.
@available(iOS 27, *)
private struct ExternalDisplayRegistration: UIViewControllerRepresentable {
    let player: UUID

    final class Controller: UIViewController {
        var registration: UISceneAccessoryRegistration?
    }

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        let configuration = UISceneConfiguration(name: "Plozz Video", sessionRole: .windowExternalDisplayNonInteractive)
        configuration.delegateClass = ExternalDisplaySceneDelegate.self
        controller.registration = controller.registerSceneAccessory(
            .externalNonInteractive(sceneConfiguration: configuration, userInfo: player)
        )
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        if let registration = controller.registration { controller.unregisterSceneAccessory(registration) }
    }
}

private struct ExternalWindowContent<Picture: View>: UIViewRepresentable {
    let window: UIWindow
    let picture: Picture

    final class Coordinator {
        weak var window: UIWindow?
        var host: UIHostingController<Picture>?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIHostingController(rootView: picture)
        host.safeAreaRegions = []
        host.view.backgroundColor = .black
        context.coordinator.host = host
        context.coordinator.window = window
        window.rootViewController = host
        window.isHidden = false
        return UIView()
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.host?.rootView = picture
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        guard let window = coordinator.window, window.rootViewController === coordinator.host else { return }
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
