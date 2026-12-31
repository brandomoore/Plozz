#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct VideoUpscalingControl: View {
    @Binding private var selection: VideoUpscaling

    public init(selection: Binding<VideoUpscaling>) {
        _selection = selection
    }

    public var body: some View {
        SettingsDescribedControl {
            #if os(tvOS)
            SettingsMenuRow(title: "Video upscaling", value: Text(selection.title)) {
                picker
            }
            .accessibilityIdentifier("video-upscaling")
            #else
            picker
                .settingsMenuPicker(inset: false)
                .accessibilityIdentifier("video-upscaling")
                .settingsSearchAnchor("video-upscaling")
            #endif
        } description: {
            help
        }
    }

    @ViewBuilder private var help: some View {
        if selection == .automatic {
            Text("Enhances videos at 720p or below, using Animation for titles marked as animated.")
        }
    }

    private var picker: some View {
        Picker("Video upscaling", selection: $selection) {
            ForEach(VideoUpscaling.allCases, id: \.self) {
                Text($0.title).tag($0)
            }
        }
    }
}

public struct DolbyVisionProfile7Control: View {
    @Binding private var selection: DolbyVisionProfile7Mode

    public init(selection: Binding<DolbyVisionProfile7Mode>) { _selection = selection }

    public var body: some View {
        #if os(tvOS)
        SettingsMenuRow(title: "Dolby Vision Profile 7", value: Text(selection.title)) { picker }
        #else
        picker.settingsMenuPicker(inset: false)
        #endif
    }

    private var picker: some View {
        Picker("Dolby Vision Profile 7", selection: $selection) {
            ForEach(DolbyVisionProfile7Mode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

public struct HDR10PlusConversionControl: View {
    @AppStorage(HDR10PlusConversion.storageKey) private var convert = false

    public init() {}

    public var body: some View {
        SettingsDescribedControl {
            Toggle("Convert HDR10+ to Dolby Vision", isOn: $convert)
        } description: {
            Text("For displays that support Dolby Vision but not HDR10+.")
        }
    }
}
#endif
