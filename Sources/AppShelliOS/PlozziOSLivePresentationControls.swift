#if os(iOS)
import AVKit
import CoreUI
import FeaturePlayback
import SwiftUI

/// This node stays mounted when controls hide; it never creates a player.
///
/// Drawn as VOD's top bar: one glass group beside the separate close button.
struct PlozziOSLivePresentationControls: View {
    let context: LiveChannelPresentationContext
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var pictureInPicture = PlozziOSPictureInPictureController()

    var body: some View {
        PlayerGlassControlGroup {
            if context.permitsExternalPresentation {
                if pictureInPicture.isAvailable || pictureInPicture.continuesPlayback {
                    Button {
                        pictureInPicture.toggle()
                    } label: {
                        Label("Picture in Picture", systemImage: "pip.enter")
                            .font(.headline)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(PlayerGlassCircleButtonStyle(diameter: 44))
                    .accessibilityIdentifier("live-channel-pip")
                    .accessibilityValue(pictureInPicture.isStarting ? "Starting" :
                        pictureInPicture.isActive ? "Active" : "Inactive")
                }
                if nativePlayerAvailable {
                    LiveAirPlayRoutePicker()
                        .frame(width: 44, height: 44)
                        .accessibilityLabel(Text(verbatim: "AirPlay"))
                        .accessibilityValue(pictureInPicture.isAirPlayActive ? "Connected" : "Not connected")
                        .accessibilityIdentifier("live-channel-airplay")
                }
            }
        }
        .foregroundStyle(.white)
        .opacity(context.showsControls ? 1 : 0)
        .allowsHitTesting(context.showsControls)
        .accessibilityHidden(!context.showsControls)
        .onAppear(perform: attach)
        .onChange(of: context.permitsExternalPresentation) { _, _ in
            attach()
        }
        .onChange(of: context.isVisible) { _, _ in
            updateCallbacks()
        }
        .onChange(of: context.sessionID) { _, _ in
            updateCallbacks()
        }
        .onChange(of: context.hasSelectedSubtitle) { _, selected in
            pictureInPicture.usesNativeSubtitles = selected
        }
        .onChange(of: automaticStartEligible) { _, _ in
            updateCallbacks()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .inactive, automaticStartEligible, pictureInPicture.isAvailable,
                  !pictureInPicture.continuesPlayback else { return }
            pictureInPicture.toggle()
        }
        .onDisappear {
            pictureInPicture.allowsAutomaticStart = false
            pictureInPicture.detach(preservingActivePresentation: true)
        }
    }

    /// Leaving the app moves live video into a Picture in Picture window only
    /// while it is playing inline, with the setting on. A radio channel has no
    /// picture to show, and a paused or multiview player has nothing to carry on.
    private var automaticStartEligible: Bool {
        context.automaticPictureInPictureEnabled && context.permitsExternalPresentation && context.intendsPlayback
            && !context.isAudioOnly
    }

    private var nativePlayerAvailable: Bool {
        (context.engine as? any PictureInPicturePresentingEngine)?
            .pictureInPicturePlayerLayer()?.player != nil
    }

    private func attach() {
        guard let engine = context.engine as? any PictureInPicturePresentingEngine else { return }
        updateCallbacks()
        pictureInPicture.attach(engine: engine)
        context.registerInvalidation { [pictureInPicture] in pictureInPicture.detach() }
    }

    private func updateCallbacks() {
        pictureInPicture.allowsAutomaticStart = automaticStartEligible
        pictureInPicture.permitsExternalPresentation = context.permitsExternalPresentation
        pictureInPicture.usesNativeSubtitles = context.hasSelectedSubtitle
        pictureInPicture.onContinuationChanged = context.continuationChanged
        pictureInPicture.restoreUI = context.restoreUI
    }
}

private struct LiveAirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = context.environment.playerControlTint
        picker.activeTintColor = picker.tintColor
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = context.environment.playerControlTint
        uiView.activeTintColor = uiView.tintColor
    }
}
#endif
