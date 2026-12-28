#if canImport(SwiftUI) && canImport(AVFoundation)
import CoreModels
import CoreUI
import SwiftUI

public struct ThemeMusicVolumeControl: View {
    @Bindable private var model: ThemeMusicSettingsModel
    @Environment(\.themeMusicPreviewController) private var controller
    @Environment(\.themeMusicPreviewResolver) private var resolvePreview
    @Environment(\.themeMusicAuthenticatedHTTPResolver) private var authenticatedHTTPResolver
    @State private var previewRequest: UUID?

    public init(model: ThemeMusicSettingsModel) {
        self.model = model
    }

    private var level: Binding<Double> {
        Binding(
            get: { model.settings.volume.level },
            set: { model.settings.volume = ThemeMusicVolume($0) }
        )
    }

    private var ownsPreview: Bool {
        previewRequest != nil && controller?.previewOwner == previewRequest
    }

    public var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 16) {
            SettingsStepper(
                options: Array(0...100),
                selection: Binding(
                    get: { Int((level.wrappedValue * 100).rounded()) },
                    set: { level.wrappedValue = Double($0) / 100 }
                ),
                compact: true,
                label: "Theme music volume",
                textTitle: { Text(Double($0) / 100, format: .percent.precision(.fractionLength(0))) }
            )
            .environment(\.settingsAdjustmentRepeatSpeed, .fast)
            .accessibilityIdentifier("theme-music-volume").settingsSearchAnchor("theme-music-volume")
            preview
        }
        #else
        let percentage = Text(level.wrappedValue, format: .percent.precision(.fractionLength(0)))
        VStack(spacing: 0) {
            LabeledContent {
                percentage.monospacedDigit()
            } label: {
                Text("Theme music volume")
            }
            .accessibilityHidden(true)
            Slider(value: level, in: 0...1, step: 0.01) {
                Text("Theme music volume")
            } onEditingChanged: { editing in
                if editing { startPreviewIfNeeded() }
            }
            .settingsControlTarget()
            .accessibilityValue(percentage)
            .accessibilityIdentifier("theme-music-volume")
        }
        .settingsIllustratedRow()
        .settingsSearchAnchor("theme-music-volume")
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
        .accessibilityIdentifier("theme-music-preview")
        .onChange(of: model.settings.volume) { _, volume in
            controller?.updateVolume(volume)
            startPreviewIfNeeded()
        }
        .task(id: previewRequest) {
            guard let previewRequest, let controller else { return }
            await controller.preview(
                owner: previewRequest,
                volume: model.settings.volume,
                resolve: resolvePreview,
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
            if controller.previewOwner == previewRequest {
                controller.updateVolume(model.settings.volume)
            }
        }
        .onDisappear {
            if let previewRequest { controller?.stopPreview(owner: previewRequest) }
        }
        if let failure = controller?.failure {
            Text(failure).settingsHelperText()
        }
    }

    private func startPreviewIfNeeded() {
        guard !ownsPreview, controller?.isBlocked == false,
              controller?.isAppActive == true else { return }
        previewRequest = UUID()
    }
}
#endif
