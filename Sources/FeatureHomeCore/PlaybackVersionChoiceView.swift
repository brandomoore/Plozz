#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public extension View {
    func playbackVersionChoice(_ model: PlaybackVersionChoiceModel) -> some View {
        modifier(PlaybackVersionChoicePresentation(model: model))
    }
}

private struct PlaybackVersionChoicePresentation: ViewModifier {
    let model: PlaybackVersionChoiceModel

    func body(content: Content) -> some View {
        #if os(tvOS)
        // A second full-screen cover can cancel the player that is waiting for this choice.
        content
            .disabled(model.prompt != nil)
            .allowsHitTesting(model.prompt == nil)
            .accessibilityHidden(model.prompt != nil)
            .overlay {
                if model.prompt != nil {
                    GeometryReader { geometry in
                        ZStack {
                            PlozzDialogBackdrop()
                            ViewThatFits(in: .vertical) {
                                PlaybackVersionChoiceView(model: model)
                                    .fixedSize(horizontal: false, vertical: true)
                                PlaybackVersionChoiceView(model: model)
                            }
                            .frame(width: min(1_100, max(0, geometry.size.width - 64)))
                            .plozzSurface(.overlay, cornerRadius: 32)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("version-choice-dialog")
                            .frame(maxHeight: min(860, max(0, geometry.size.height - 64)))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        #else
        content.plozzSheet(isPresented: Binding(
            get: { model.prompt != nil },
            set: { if !$0 { model.cancel() } }
        )) {
            PlaybackVersionChoiceView(model: model)
                .interactiveDismissDisabled()
        }
        #endif
    }
}

public struct PlaybackVersionChoiceView: View {
    let model: PlaybackVersionChoiceModel
    @Environment(\.themePalette) private var palette

    public init(model: PlaybackVersionChoiceModel) { self.model = model }

    public var body: some View {
        if let prompt = model.prompt {
            #if os(iOS)
            NavigationStack {
                PlaybackVersionChoiceContent(model: model, prompt: prompt)
                    .navigationTitle("Choose a version")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", systemImage: "xmark") { model.cancelPrompt(prompt.id) }
                                .labelStyle(.iconOnly)
                                .accessibilityIdentifier("version-choice-cancel")
                        }
                    }
            }
            .tint(palette.accent)
            #else
            VStack(spacing: 0) {
                PlaybackVersionChoiceContent(model: model, prompt: prompt)
                #if os(tvOS)
                if prompt.needsIntroduction { cancelButton(prompt) }
                #else
                cancelButton(prompt)
                #endif
            }
            #if os(tvOS)
            .onExitCommand { model.cancelPrompt(prompt.id) }
            .accessibilityAction(.escape) { model.cancelPrompt(prompt.id) }
            #endif
            #endif
        }
    }

    private func cancelButton(_ prompt: PlaybackVersionChoiceModel.Prompt) -> some View {
        Button("Cancel") { model.cancelPrompt(prompt.id) }
            .plozzActionButton(role: .secondary)
            .accessibilityIdentifier("version-choice-cancel")
            .padding()
    }
}

#if os(iOS)
public struct PlayerVersionChoiceOverlay: View {
    let model: PlaybackVersionChoiceModel
    @Environment(\.themePalette) private var palette

    public init(model: PlaybackVersionChoiceModel) { self.model = model }

    public var body: some View {
        if let prompt = model.prompt {
            PlaybackVersionChoiceContent(model: model, prompt: prompt, showsPageHeader: true)
                .settingsPageBackground(paintsDialogBackground: true)
                .tint(palette.accent)
                .environment(\.colorScheme, palette.isLight ? .light : .dark)
        }
    }
}
#endif

private struct PlaybackVersionChoiceContent: View {
    let model: PlaybackVersionChoiceModel
    let prompt: PlaybackVersionChoiceModel.Prompt
    var showsPageHeader = false

    #if os(iOS)
    private var closeButton: some View {
        Button("Close", systemImage: "xmark") { model.cancelPrompt(prompt.id) }
            .plozziOSPageAction()
            .accessibilityIdentifier("version-choice-cancel")
    }

    private var versionList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if showsPageHeader {
                    PlozziOSPageHeader(Text("Choose a version")) { closeButton }
                }
                Text(verbatim: prompt.item.title)
                    .font(.headline)
                    .plozzForeground(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                MediaVersionChoiceRows(versions: prompt.versions, selectedVersionID: prompt.selectedVersionID) {
                    model.chooseVersion($0, promptID: prompt.id)
                }
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
    #endif

    var body: some View {
        if prompt.needsIntroduction {
            FirstUseChoiceView(
                symbol: "square.stack",
                title: "How should versions be selected?",
                actions: [
                    .init("Ask every time", identifier: "version-choice-ask") {
                        model.chooseMode(.askEveryTime, promptID: prompt.id)
                    },
                    .init("Choose automatically", identifier: "version-choice-automatic") {
                        model.chooseMode(.automatic, promptID: prompt.id)
                    },
                    .init("Use first from server", identifier: "version-choice-server-order") {
                        model.chooseMode(.serverOrder, promptID: prompt.id)
                    }
                ],
                footer: "Change this any time in Settings > Playback > Version selection.",
                titleAccessory: AnyView(AutomaticVersionInfoButton())
            )
            #if os(iOS)
            .safeAreaInset(edge: .top, alignment: .leading) {
                if showsPageHeader {
                    closeButton.padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                }
            }
            #endif
        } else {
            #if os(iOS)
            versionList
            #else
            PlaybackVersionChoiceList(prompt: prompt) {
                model.chooseVersion($0, promptID: prompt.id)
            }
            #endif
        }
    }
}

#if !os(iOS)
private struct PlaybackVersionChoiceList: View {
    let prompt: PlaybackVersionChoiceModel.Prompt
    let select: (String) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @FocusState private var focusedID: String?
    #if os(tvOS)
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @State private var moreBelow = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                VersionChoiceHeader(title: prompt.item.title)
                #else
                Text("Choose a version")
                    .font(.title.bold())
                    .foregroundStyle(palette.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: prompt.item.title)
                    .font(.headline)
                    .foregroundStyle(palette.secondaryText)
                #endif
                ForEach(prompt.versions) { version in
                    MediaVersionChoiceButton(
                        presentation: .init(version, locale: locale),
                        isSelected: prompt.selectedVersionID == version.id,
                        isFocused: focusedID == version.id
                    ) {
                        select(version.id)
                    }
                    .focused($focusedID, equals: version.id)
                    .accessibilityIdentifier("version-choice-\(version.id)")
                }
            }
            .padding(32)
            .frame(maxWidth: 1_100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        #if os(tvOS)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY < geometry.contentSize.height - 1
        } action: { _, overflow in
            moreBelow = overflow
        }
        .verticalEdgeFadeMask(topFade: 0, bottomFade: moreBelow && !reduceTransparency ? 112 : 0)
        .defaultFocus($focusedID, prompt.versions.first?.id, priority: .userInitiated)
        .onAppear { focusedID = prompt.versions.first?.id }
        #endif
    }
}
#endif

#if os(tvOS)
private struct VersionChoiceHeader: View {
    let title: String // l10n:content — provider-supplied media title
    @Environment(\.themePalette) private var palette

    var body: some View {
        let heading = Text("Choose a version")
            .font(.callout.weight(.semibold))
            .foregroundStyle(palette.primaryText)
            .accessibilityAddTraits(.isHeader)
        let item = Text(verbatim: title)
            .font(.callout)
            .foregroundStyle(palette.secondaryText)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 24) {
                heading
                Spacer(minLength: 0)
                item
            }
            VStack(alignment: .leading, spacing: 4) {
                heading
                item
            }
        }
    }
}
#endif

#endif
