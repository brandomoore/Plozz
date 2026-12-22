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
        ExternalVideoDisplay.shared.connect(window)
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
    private var windows: [UIWindow] = []
    private var players: [UUID] = []

    func connect(_ window: UIWindow) {
        guard !windows.contains(window) else { return }
        windows.append(window)
    }

    func disconnect(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
        windows.removeAll { $0 === window }
    }

    func setEligible(_ eligible: Bool, player: UUID) {
        if eligible {
            if !players.contains(player) { players.append(player) }
        } else {
            players.removeAll { $0 == player }
        }
    }

    func destination(for player: UUID) -> UIWindow? {
        players.last == player ? windows.first : nil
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
