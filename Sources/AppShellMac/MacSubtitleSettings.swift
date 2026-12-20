#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

struct MacPlayerSubtitleProvider: MacSubtitleEditorProvider {
    let appearance: ThemeSettingsModel?

    func editor(model: SubtitleStyleModel, live: Bool, bitmap: Bool, dismiss: @escaping () -> Void) -> AnyView {
        AnyView(MacPlayerSubtitleEditor(model: model, live: live, bitmap: bitmap, dismiss: dismiss)
            .macAppearance(appearance))
    }
}

private struct MacPlayerSubtitleEditor: View {
    let model: SubtitleStyleModel
    let live: Bool
    let bitmap: Bool
    let dismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Customize subtitle style").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done", action: dismiss).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.top, 16)
            MacSubtitleSettings(model: model, supportsLiveTV: live, live: live, inPlayer: true, bitmap: bitmap)
                .formStyle(.grouped)
        }
        .modifier(MacPlayerGlass(RoundedRectangle(cornerRadius: 22)))
        .onExitCommand(perform: dismiss)
        .accessibilityIdentifier("player-subtitle-editor")
    }
}

struct MacSubtitleSettings: View {
    @Bindable var model: SubtitleStyleModel
    let supportsLiveTV: Bool
    @State var live = false
    @State var section = SettingsSearchSubtitlePage.appearance
    var viewer: MacViewer?
    var inPlayer = false
    var bitmap = false
    @State private var confirmingReset = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        let editingLive = live && supportsLiveTV
        let page = section.availablePage(isLiveTV: editingLive)
        let inherits = !inPlayer && editingLive && !model.usesSeparateLiveTVStyle
        let saved = editingLive ? $model.resolvedLiveTVStyle : $model.style
        let style = Binding(get: { saved.wrappedValue }, set: { proposed in
            let current = saved.wrappedValue
            let next = current.applyingEdit(proposed, displayed: current)
            if current != next { saved.wrappedValue = next }
        })
        let resetTitle: LocalizedStringKey = editingLive ? "Reset Live TV subtitle style?" : "Reset library subtitle style?"
        VStack(spacing: 0) {
            if supportsLiveTV && !inPlayer {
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
            if !bitmap {
                if !inPlayer {
                    MacSubtitlePreview(style: style.wrappedValue, section: page)
                        .padding(.horizontal, 20)
                }
                let picker = Picker("Subtitle appearance", selection: Binding(get: { page }, set: { section = $0 })) {
                    Text("Text").tag(SettingsSearchSubtitlePage.appearance)
                    Text("Outline").tag(SettingsSearchSubtitlePage.outline)
                    Text("Background").tag(SettingsSearchSubtitlePage.background)
                    if !editingLive {
                        Text("Secondary").tag(SettingsSearchSubtitlePage.dual)
                    }
                    Text("Formatting").tag(SettingsSearchSubtitlePage.formatting)
                }
                ViewThatFits(in: .horizontal) {
                    picker.pickerStyle(.segmented).labelsHidden()
                    picker.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                    picker.pickerStyle(.menu).labelsHidden()
                }
                .padding(.horizontal, 20).padding(.top, inPlayer ? 0 : 12)
            }
            Form {
                if !editingLive, let viewer {
                    @Bindable var playback = viewer.playback
                    MacSubtitlePreferences(behavior: viewer.subtitleBehavior, policy: viewer.subtitlePolicy)
                    Toggle("Remember subtitles per series", isOn: $playback.settings.rememberSubtitleTrackPerSeries)
                        .toggleStyle(MacSettingsSwitchStyle())
                        .macSetting("subtitle-remember")
                }
                if bitmap {
                    positionControls(style)
                    Text("Bottom of video moves lower captions, not artwork. Image subtitles keep their original font and color.")
                        .foregroundStyle(.secondary).font(.callout)
                } else {
                    switch page {
                    case .appearance:
                        textControls(style)
                        positionControls(style)
                    case .outline: outlineControls(style)
                    case .background: backgroundControls(style)
                    case .formatting:
                        Toggle("Use File Positions", isOn: style.usesSourcePosition).macSetting("file-position")
                        Toggle("Use File Colors", isOn: style.usesSourceColors).macSetting("file-colors")
                        Toggle("Use Bold and Italic", isOn: style.usesSourceEmphasis).macSetting("file-emphasis")
                    case .dual:
                        secondaryControls(Binding(get: { style.wrappedValue.secondary ?? .init() },
                                                  set: { style.wrappedValue.secondary = $0 }))
                    }
                }
            }
            .id(page)
            .toggleStyle(MacSettingsSwitchStyle())
            .scrollContentBackground(.hidden)
            .modifier(SubtitleInspectorScroll(inPlayer: inPlayer))
            .disabled(inherits)
            if !bitmap {
                Button("Reset to App Default") { confirmingReset = true }
                    .disabled(inherits || style.wrappedValue == style.wrappedValue.resettingAppearance)
                    .confirmationDialog(resetTitle, isPresented: $confirmingReset, titleVisibility: .visible) {
                        Button("Reset Style", role: .destructive) { saved.wrappedValue = saved.wrappedValue.resettingAppearance }
                    } message: {
                        Text("This resets text, background and secondary subtitles.")
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
            }
        }
        .padding(.top, 16)
        .tint(palette.accent)
        .preference(key: MacSubtitlePreviewPage.self, value: inPlayer && !bitmap ? page : nil)
    }

    @ViewBuilder private func textControls(_ style: Binding<SubtitleStyle>) -> some View {
        LabeledContent("Font") {
            Menu {
                Picker("Font", selection: Binding(get: {
                    style.wrappedValue.systemFont == nil ? style.wrappedValue.fontFamily : nil
                }, set: { family in
                    guard let family else { return }
                    var next = style.wrappedValue
                    next.systemFont = nil
                    next.fontDescriptor = nil
                    next.fontFamily = family
                    style.wrappedValue = next
                })) {
                    ForEach(SubtitleFontFamily.allCases, id: \.self) { Text(verbatim: $0.displayName).tag(Optional($0)) }
                    if style.wrappedValue.systemFont != nil {
                        Text(verbatim: fontName(style.wrappedValue)).tag(SubtitleFontFamily?.none)
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Menu("System Fonts") {
                    ForEach(Self.systemFonts, id: \.fontName) { font in
                        let selection = SubtitleSystemFont.named(font.fontName)
                        Toggle(isOn: Binding(
                            get: { style.wrappedValue.systemFont == selection },
                            set: { if $0 { style.wrappedValue.systemFont = selection } }
                        )) {
                            Text(verbatim: font.familyName ?? font.fontName).font(Font(font))
                        }
                    }
                }
            } label: {
                Text(verbatim: fontName(style.wrappedValue))
            }
            // The form's switch style hides inline picker items in native menus.
            .toggleStyle(.automatic)
        }.macSetting("subtitle-font")
        let weights = style.wrappedValue.availableFontWeights
        Picker("Weight", selection: Binding(get: { style.wrappedValue.fontWeight.snapped(to: weights) },
                                            set: { style.wrappedValue.fontWeight = $0 })) {
            ForEach(weights, id: \.self) { Text($0.displayName).tag($0) }
        }
        .macSetting("style-weight")
        percentage("Size", style.fontScale, range: SubtitleStyle.fontScaleRange, step: SubtitleStyle.fontScaleStep)
            .macSetting("subtitle-size")
        color("Text Color", style.textColor).macSetting("subtitle-color")
        percentage("Text Opacity", style.textColor.alpha).macSetting("style-text-opacity")
        percentage("Overall Opacity", style.opacity, range: 0.2...1).macSetting("style-opacity")
    }

    private static let systemFonts = NSFontManager.shared.availableFontFamilies
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        .compactMap { NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: NSFont.systemFontSize) }

    private func fontName(_ style: SubtitleStyle) -> String {
        if case .named(let name) = style.systemFont { return NSFont(name: name, size: 14)?.familyName ?? name }
        return style.fontFamily.displayName
    }

    @ViewBuilder private func positionControls(_ style: Binding<SubtitleStyle>) -> some View {
        Picker("Position", selection: style.positionReference) {
            ForEach(SubtitleStyle.PositionReference.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }.macSetting("subtitle-reference")
        if !bitmap || style.wrappedValue.positionReference == .picture {
            percentage("Vertical offset", style.verticalPosition, range: SubtitleStyle.verticalPositionRange,
                       step: SubtitleStyle.verticalPositionStep).macSetting("subtitle-position")
        }
        if !bitmap {
            Picker("Extra Line Position", selection: style.verticalAnchor) {
                ForEach(SubtitleStyle.VerticalAnchor.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.macSetting("style-extra-line")
            percentage("Horizontal Offset", style.horizontalOffset, range: -1...1).macSetting("style-horizontal")
        }
        Toggle(isOn: style.avoidsPlayerControls) { Text(SubtitleStyle.controlAvoidanceTitle) }
            .macSetting("subtitle-avoid-controls")
    }

    @ViewBuilder private func outlineControls(_ style: Binding<SubtitleStyle>) -> some View {
        Picker("Text Edge", selection: style.edge.style) {
            ForEach(SubtitleEdgeStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }.macSetting("edge-style")
        if style.wrappedValue.edge.style != .none {
            color("Edge Color", style.edge.color, opacity: true).macSetting("edge-color")
            points("Edge Thickness", style.edge.thickness, maximum: 10, step: 0.5).macSetting("edge-thickness")
        }
        Toggle("Outline", isOn: style.border.isEnabled).macSetting("outline-enabled")
        if style.wrappedValue.border.isEnabled {
            color("Outline Color", style.border.color, opacity: true).macSetting("outline-color")
            points("Outline Width", style.border.width, maximum: 10, step: 0.5).macSetting("outline-width")
        }
    }

    @ViewBuilder private func backgroundControls(_ style: Binding<SubtitleStyle>) -> some View {
        let box = style.background
        Toggle("Show background", isOn: box.isEnabled)
            .toggleStyle(MacSettingsSwitchStyle())
            .macSetting("window-enabled")
        if box.wrappedValue.isEnabled {
            color("Color", box.color).macSetting("window-color")
            percentage("Opacity", box.color.alpha).macSetting("window-opacity")
            points("Corner Radius", box.cornerRadius).macSetting("window-corners")
            points("Horizontal padding", box.horizontalPadding).macSetting("window-padding-x")
            points("Vertical padding", box.verticalPadding).macSetting("window-padding-y")
        }
        color("Line Background Color", style.glyphBackground).macSetting("line-background-color")
        percentage("Line Background Opacity", style.glyphBackground.alpha).macSetting("line-background-opacity")
    }

    @ViewBuilder private func secondaryControls(_ second: Binding<SubtitleStyle.Secondary>) -> some View {
        Picker("Placement", selection: second.placement) {
            Text("Above").tag(SubtitleStyle.Secondary.Placement.above)
            Text("Below").tag(SubtitleStyle.Secondary.Placement.below)
        }
        .macSetting("dual-placement")
        points("Gap", second.gap, maximum: 24).macSetting("dual-gap")
        Toggle("Distinct Style", isOn: second.differentiate)
            .toggleStyle(MacSettingsSwitchStyle())
            .macSetting("dual-distinct")
        if second.wrappedValue.differentiate {
            percentage("Size", second.relativeScale, range: 0.5...1).macSetting("dual-size")
            color("Color", second.textColor).macSetting("dual-color")
        }
    }

    private func color(_ title: LocalizedStringKey, _ value: Binding<SubtitleColor>, opacity: Bool = false) -> some View {
        ColorPicker(title, selection: Binding(get: {
            let rgba = value.wrappedValue
            return Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: opacity ? rgba.alpha : 1)
        }, set: { selection in
            guard let rgb = NSColor(selection).usingColorSpace(.sRGB) else { return }
            value.wrappedValue = .init(red: rgb.redComponent, green: rgb.greenComponent,
                                       blue: rgb.blueComponent, alpha: opacity ? rgb.alphaComponent : value.wrappedValue.alpha)
        }), supportsOpacity: opacity)
    }

    private func percentage(_ title: LocalizedStringKey, _ value: Binding<Double>,
                            range: ClosedRange<Double> = 0...1, step: Double = 0.05) -> some View {
        let percent = Text(value.wrappedValue, format: .percent.precision(.fractionLength(0...1)))
        return LabeledContent(title) {
            // A stepped Mac slider draws a tick for each of the 381 font sizes.
            Slider(value: Binding(get: { value.wrappedValue }, set: { proposed in
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, (proposed / step).rounded() * step))
            }), in: range)
                .accessibilityLabel(Text(title)).accessibilityValue(percent)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
                    case .decrement: value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
                    @unknown default: break
                    }
                }
            percent.monospacedDigit().frame(minWidth: 48, alignment: .trailing).accessibilityHidden(true)
        }
    }

    private func points(_ title: LocalizedStringKey, _ value: Binding<Double>, maximum: Double = 40, step: Double = 2) -> some View {
        let points = Text("\(value.wrappedValue, format: .number) pt")
        return LabeledContent(title) {
            points.monospacedDigit().accessibilityHidden(true)
            Stepper(title, value: value, in: 0...maximum, step: step).labelsHidden().accessibilityValue(points)
        }
    }
}

private struct SubtitleInspectorScroll: ViewModifier {
    let inPlayer: Bool
    @State private var viewport = Viewport()

    private struct Viewport: Equatable {
        var height: CGFloat?
        var moreAbove = false
        var moreBelow = false
    }

    func body(content: Content) -> some View {
        if inPlayer {
            content
                .scrollIndicators(.visible, axes: .vertical)
                .scrollIndicatorsFlash(onAppear: true)
                .onScrollGeometryChange(for: Viewport.self) { geometry in
                    let height = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                    return Viewport(height: height > 0 ? height : nil,
                                    moreAbove: geometry.visibleRect.minY > 1,
                                    moreBelow: geometry.visibleRect.maxY < geometry.contentSize.height - 1)
                } action: { _, value in viewport = value }
                .frame(maxHeight: viewport.height)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [viewport.moreAbove ? .clear : .black, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 16)
                        Color.black
                        LinearGradient(colors: [.black, viewport.moreBelow ? .clear : .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 24)
                    }
                }
                .overlay(alignment: .bottom) {
                    if viewport.moreBelow {
                        Image(systemName: "chevron.down").font(.caption.bold())
                            .accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}

private struct MacSubtitlePreview: View {
    let style: SubtitleStyle
    let section: SettingsSearchSubtitlePage

    var body: some View {
        GeometryReader { canvas in
            let factor = max(1, style.fontScale / (section == .dual ? 1.25 : 2))
            MacCaptionStack(style: style, size: 18, dual: false, primary: [], secondary: [],
                            videoSize: CGSize(width: 5, height: 1), samplePage: section)
                .frame(width: canvas.size.width * factor, height: canvas.size.height * factor)
                .scaleEffect(1 / factor, anchor: .topLeading)
        }
        .padding(10)
        .frame(height: 120)
        .background(LinearGradient(colors: [.indigo, .black], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: CardGeometry.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Subtitle preview")
        .accessibilityIdentifier("subtitle-style-preview")
        .allowsHitTesting(false)
    }
}
#endif
