#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SwiftUI

struct MacSubtitleSettings: View {
    @Bindable var model: SubtitleStyleModel
    let supportsLiveTV: Bool
    @State var live = false
    @State var section = Section.text

    enum Section { case text, background, secondary }

    var body: some View {
        let editingLive = live && supportsLiveTV
        let inherits = editingLive && !model.usesSeparateLiveTVStyle
        let style = editingLive ? $model.resolvedLiveTVStyle : $model.style
        VStack(spacing: 12) {
            if supportsLiveTV {
                Picker("Subtitles", selection: $live) {
                    Text("Library").tag(false)
                    Text("Live TV").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if editingLive {
                    Toggle("Use separate Live TV style", isOn: $model.usesSeparateLiveTVStyle)
                }
            }
            MacCaptionStack(style: style.wrappedValue, size: 18, dual: section == .secondary,
                            primary: [.text(Text("Subtitle preview"))], secondary: [.text(Text("Second language"))])
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: editingLive ? 102 : 132)
            .background(LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: .rect(cornerRadius: 12))
            .clipShape(.rect(cornerRadius: 12))
            Picker("Appearance", selection: $section) {
                Text("Text").tag(Section.text)
                Text("Background").tag(Section.background)
                Text("Secondary").tag(Section.secondary)
            }.pickerStyle(.segmented).labelsHidden()
            Form {
                switch section {
                case .text: textControls(style)
                case .background: backgroundControls(style.background)
                case .secondary:
                    secondaryControls(Binding(get: { style.wrappedValue.secondary ?? .init() },
                                              set: { style.wrappedValue.secondary = $0 }))
                }
                Button("Reset Subtitle Style") { style.wrappedValue = .default }
            }
            .scrollContentBackground(.hidden)
            .disabled(inherits)
        }.padding([.top, .horizontal], 20)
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
        Picker("Weight", selection: style.fontWeight) {
            ForEach(style.wrappedValue.fontFamily.availableWeights, id: \.self) { Text($0.displayName).tag($0) }
        }
        percentage("Size", style.fontScale, range: SubtitleStyle.fontScaleRange, step: SubtitleStyle.fontScaleStep)
        color("Text color", style.textColor)
        percentage("Opacity", style.opacity)
    }

    @ViewBuilder private func backgroundControls(_ box: Binding<SubtitleStyle.Background>) -> some View {
        Toggle("Background", isOn: box.isEnabled)
        if box.wrappedValue.isEnabled {
            color("Background color", box.color)
            percentage("Background opacity", box.color.alpha)
            points("Corner radius", box.cornerRadius)
            points("Horizontal padding", box.horizontalPadding)
            points("Vertical padding", box.verticalPadding)
        }
    }

    @ViewBuilder private func secondaryControls(_ second: Binding<SubtitleStyle.Secondary>) -> some View {
        Picker("Placement", selection: second.placement) {
            Text("Above").tag(SubtitleStyle.Secondary.Placement.above)
            Text("Below").tag(SubtitleStyle.Secondary.Placement.below)
        }
        points("Gap", second.gap, maximum: 24)
        Toggle("Distinct style", isOn: second.differentiate)
        if second.wrappedValue.differentiate {
            percentage("Size", second.relativeScale, range: 0.5...1)
            color("Text color", second.textColor)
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
        LabeledContent(title) {
            Slider(value: value, in: range, step: step).accessibilityLabel(Text(title))
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
        }
    }

    private func points(_ title: LocalizedStringKey, _ value: Binding<Double>, maximum: Double = 40) -> some View {
        LabeledContent(title) {
            Text(value.wrappedValue, format: .number).monospacedDigit()
            Stepper(title, value: value, in: 0...maximum, step: 2).labelsHidden()
        }
    }
}
#endif
