#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

struct MacSubtitleSettings: View {
    @Bindable var model: SubtitleStyleModel
    let supportsLiveTV: Bool
    @State var live = false
    @State var section = Section.text
    var playback: PlaybackSettingsModel?
    @State private var confirmingReset = false
    @Environment(\.themePalette) private var palette

    enum Section { case text, background, secondary }

    var body: some View {
        let editingLive = live && supportsLiveTV
        let inherits = editingLive && !model.usesSeparateLiveTVStyle
        let style = editingLive ? $model.resolvedLiveTVStyle : $model.style
        let resetTitle: LocalizedStringKey = editingLive ? "Reset Live TV subtitle style?" : "Reset library subtitle style?"
        VStack(spacing: 0) {
            if supportsLiveTV {
                HStack {
                    Picker("Style for", selection: $live) {
                        Text("Library").tag(false)
                        Text("Live TV").tag(true)
                    }
                    .pickerStyle(.menu).fixedSize()
                    Spacer()
                    if editingLive {
                        Toggle("Use separate style", isOn: $model.usesSeparateLiveTVStyle)
                            .toggleStyle(MacSettingsSwitchStyle())
                            .macSetting("live-subtitle-style")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            MacSubtitlePreview(style: style.wrappedValue, dual: section == .secondary)
                .padding(.horizontal, 20)
            HStack {
                Picker("Subtitle appearance", selection: $section) {
                    Text("Text").tag(Section.text)
                    Text("Background").tag(Section.background)
                    Text("Secondary").tag(Section.secondary)
                }.pickerStyle(.segmented).labelsHidden()
                Spacer()
                Button("Reset Style…") { confirmingReset = true }
                    .disabled(inherits || style.wrappedValue == .default)
                    .confirmationDialog(resetTitle, isPresented: $confirmingReset, titleVisibility: .visible) {
                        Button("Reset Style", role: .destructive) { style.wrappedValue = .default }
                    } message: {
                        Text("This resets text, background and secondary subtitles.")
                    }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            Form {
                if !editingLive, let playback {
                    @Bindable var playback = playback
                    Toggle("Remember subtitles per series", isOn: $playback.settings.rememberSubtitleTrackPerSeries)
                        .toggleStyle(MacSettingsSwitchStyle())
                        .macSetting("subtitle-remember")
                }
                switch section {
                case .text: textControls(style)
                case .background: backgroundControls(style.background)
                case .secondary:
                    secondaryControls(Binding(get: { style.wrappedValue.secondary ?? .init() },
                                              set: { style.wrappedValue.secondary = $0 }))
                }
            }
            .id(section)
            .scrollContentBackground(.hidden)
            .disabled(inherits)
        }
        .padding(.top, 16)
        .tint(palette.accent)
    }

    @ViewBuilder private func textControls(_ style: Binding<SubtitleStyle>) -> some View {
        Picker("Font", selection: Binding(get: { style.wrappedValue.fontFamily }, set: { family in
            var next = style.wrappedValue
            next.fontFamily = family
            next.fontWeight = next.fontWeight.snapped(to: family.availableWeights)
            style.wrappedValue = next
        })) {
            ForEach(SubtitleFontFamily.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .macSetting("subtitle-font")
        Picker("Weight", selection: style.fontWeight) {
            ForEach(style.wrappedValue.fontFamily.availableWeights, id: \.self) { Text($0.displayName).tag($0) }
        }
        .macSetting("style-weight")
        percentage("Size", style.fontScale, range: SubtitleStyle.fontScaleRange, step: SubtitleStyle.fontScaleStep)
            .macSetting("subtitle-size")
        color("Text color", style.textColor).macSetting("subtitle-color")
        percentage("Opacity", style.opacity).macSetting("style-text-opacity")
    }

    @ViewBuilder private func backgroundControls(_ box: Binding<SubtitleStyle.Background>) -> some View {
        Toggle("Show background", isOn: box.isEnabled)
            .toggleStyle(MacSettingsSwitchStyle())
            .macSetting("window-enabled")
        if box.wrappedValue.isEnabled {
            color("Background color", box.color).macSetting("window-color")
            percentage("Background opacity", box.color.alpha).macSetting("window-opacity")
            points("Corner radius", box.cornerRadius).macSetting("window-corners")
            points("Horizontal padding", box.horizontalPadding).macSetting("window-padding-x")
            points("Vertical padding", box.verticalPadding).macSetting("window-padding-y")
        }
    }

    @ViewBuilder private func secondaryControls(_ second: Binding<SubtitleStyle.Secondary>) -> some View {
        Picker("Placement", selection: second.placement) {
            Text("Above").tag(SubtitleStyle.Secondary.Placement.above)
            Text("Below").tag(SubtitleStyle.Secondary.Placement.below)
        }
        .macSetting("dual-placement")
        points("Gap", second.gap, maximum: 24).macSetting("dual-gap")
        Toggle("Use a different size and color", isOn: second.differentiate)
            .toggleStyle(MacSettingsSwitchStyle())
            .macSetting("dual-distinct")
        if second.wrappedValue.differentiate {
            percentage("Relative size", second.relativeScale, range: 0.5...1).macSetting("dual-size")
            color("Text color", second.textColor).macSetting("dual-color")
        }
    }

    private func color(_ title: LocalizedStringKey, _ value: Binding<SubtitleColor>) -> some View {
        ColorPicker(title, selection: Binding(get: {
            let rgba = value.wrappedValue
            return Color(red: rgba.red, green: rgba.green, blue: rgba.blue)
        }, set: { selection in
            guard let rgb = NSColor(selection).usingColorSpace(.sRGB) else { return }
            value.wrappedValue = .init(red: rgb.redComponent, green: rgb.greenComponent,
                                       blue: rgb.blueComponent, alpha: value.wrappedValue.alpha)
        }), supportsOpacity: false)
    }

    private func percentage(_ title: LocalizedStringKey, _ value: Binding<Double>,
                            range: ClosedRange<Double> = 0...1, step: Double = 0.05) -> some View {
        let percent = Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
        return LabeledContent(title) {
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(Text(title)).accessibilityValue(percent)
            percent.monospacedDigit().frame(minWidth: 48, alignment: .trailing).accessibilityHidden(true)
        }
    }

    private func points(_ title: LocalizedStringKey, _ value: Binding<Double>, maximum: Double = 40) -> some View {
        let points = Text("\(value.wrappedValue, format: .number) pt")
        return LabeledContent(title) {
            points.monospacedDigit().accessibilityHidden(true)
            Stepper(title, value: value, in: 0...maximum, step: 2).labelsHidden().accessibilityValue(points)
        }
    }
}

private struct MacSubtitlePreview: View {
    let style: SubtitleStyle
    let dual: Bool

    var body: some View {
        GeometryReader { canvas in
            let size = canvas.size
            MacCaptionStack(style: style, size: 18, dual: dual,
                            primary: [.text(Text("Subtitle preview"))], secondary: [.text(Text("Second language"))])
                .fixedSize()
                .visualEffect { effect, caption in
                    effect.scaleEffect(min(1, size.width / max(1, caption.size.width),
                                           size.height / max(1, caption.size.height)))
                }
                .frame(width: size.width, height: size.height)
        }
        .padding(10)
        .frame(height: 120)
        .background(LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
        .accessibilityIdentifier("subtitle-style-preview")
        .allowsHitTesting(false)
    }
}
#endif
