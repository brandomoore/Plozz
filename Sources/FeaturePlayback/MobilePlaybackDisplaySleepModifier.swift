enum MobilePlaybackDisplaySleepPolicy {
    static func shouldStayAwake(
        playbackActive: Bool, isVisible: Bool, sceneIsActive: Bool
    ) -> Bool {
        playbackActive && isVisible && sceneIsActive
    }
}

#if os(iOS)
import CoreUI
import SwiftUI

@MainActor
struct MobilePlaybackDisplaySleepModifier: ViewModifier {
    let playbackActive: Bool
    let sceneIsActive: Bool
    @State private var isVisible = false
    @State private var wakeLease: DisplayWakeLease

    init(playbackActive: Bool, sceneIsActive: Bool, wakeLease: DisplayWakeLease? = nil) {
        self.playbackActive = playbackActive
        self.sceneIsActive = sceneIsActive
        _wakeLease = State(initialValue: wakeLease ?? DisplayWakeLease())
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                isVisible = true
                updateWakeLease()
            }
            .onChange(of: playbackActive) { _, _ in updateWakeLease() }
            .onChange(of: sceneIsActive) { _, _ in updateWakeLease() }
            .onDisappear {
                isVisible = false
                wakeLease.allowSleep()
            }
    }

    private func updateWakeLease() {
        wakeLease.keepAwake(MobilePlaybackDisplaySleepPolicy.shouldStayAwake(
            playbackActive: playbackActive,
            isVisible: isVisible,
            sceneIsActive: sceneIsActive
        ))
    }
}
#endif
