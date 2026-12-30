#if canImport(SwiftUI) && canImport(AVFoundation)
import CoreModels
import CoreUI
import SwiftUI

struct AmbientVolumeControl: View {
    let audio: AmbientAudio
    @Binding var volume: AmbientVolume
    @Environment(\.themeMusicPreviewController) private var controller
    @Environment(\.themeMusicPreviewResolver) private var resolvePreview
    @Environment(\.themeMusicAuthenticatedHTTPResolver) private var authenticatedHTTPResolver
    @State private var previewRequest: UUID?

    init(themeMusic: ThemeMusicSettingsModel) {
        audio = .themeMusic
        _volume = Bindable(themeMusic).settings.volume
    }

    init(trailers: HeroBackgroundSettingsModel) {
        audio = .trailer
        _volume = Bindable(trailers).settings.trailerVolume
    }

    private var searchID: String { audio == .trailer ? "trailer-volume" : "theme-music-volume" }

    private var ownsPreview: Bool {
        previewRequest != nil && controller?.previewOwner == previewRequest
    }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 16) {
            SettingsStepper(
                options: Array(0...100),
                selection: Binding(
                    get: { Int((volume.level * 100).rounded()) },
                    set: { adjust(Double($0) / 100) }
                ),
                compact: true,
                label: audio.title,
                textTitle: { Text(Double($0) / 100, format: .percent.precision(.fractionLength(0))) }
            )
            .environment(\.settingsAdjustmentRepeatSpeed, .fast)
            .accessibilityIdentifier(searchID).settingsSearchAnchor(searchID)
            preview
        }
        #else
        let percentage = Text(volume.level, format: .percent.precision(.fractionLength(0)))
        VStack(spacing: 0) {
            LabeledContent {
                percentage.monospacedDigit()
            } label: {
                Text(audio.title)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(get: { volume.level }, set: adjust), in: 0...1, step: 0.01) {
                Text(audio.title)
            } onEditingChanged: { editing in
                if editing { startPreviewIfNeeded() }
            }
            .settingsControlTarget()
            .accessibilityValue(percentage)
            .accessibilityIdentifier(searchID)
            .settingsSearchAnchor(searchID)
        }
        .settingsIllustratedRow()
        preview
        #endif
    }

    @ViewBuilder private var preview: some View {
        Button {
            if ownsPreview, let previewRequest {
                controller?.stopPreview(owner: previewRequest)
                self.previewRequest = nil
            } else {
                previewRequest = UUID()
            }
        } label: {
            if ownsPreview {
                Label("Stop preview", systemImage: "stop.fill")
            } else {
                Label("Play preview", systemImage: "play.fill")
            }
        }
        .settingsActionRow()
        .disabled(controller == nil || controller?.isBlocked == true)
        .accessibilityIdentifier(audio.previewID)
        .accessibilityHint(Text(audio.title))
        .onChange(of: volume) { _, volume in
            if ownsPreview { controller?.updateVolume(volume) }
        }
        .onChange(of: controller?.previewOwner) { _, owner in
            if let owner, owner != previewRequest { previewRequest = nil }
        }
        .task(id: previewRequest) {
            guard !Task.isCancelled, let previewRequest, let controller else { return }
            await controller.preview(
                owner: previewRequest,
                volume: volume,
                resolve: audio == .themeMusic ? resolvePreview : { nil },
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
            if controller.previewOwner == previewRequest {
                controller.updateVolume(volume)
            }
        }
        .onDisappear {
            if let previewRequest { controller?.stopPreview(owner: previewRequest) }
        }
        if previewRequest != nil, let failure = controller?.failure {
            Text(failure).settingsHelperText()
        }
    }

    private func adjust(_ level: Double) {
        volume = AmbientVolume(level)
        startPreviewIfNeeded()
    }

    private func startPreviewIfNeeded() {
        guard !ownsPreview, controller?.isBlocked == false,
              controller?.isAppActive == true else { return }
        previewRequest = UUID()
    }
}
#endif
