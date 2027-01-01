import CoreUI
import SwiftUI

struct LiveTVSetupActionLabel: View {
    let title: LocalizedStringResource
    let symbol: String

    var body: some View {
        SettingsRowLabel(icon: symbol, title: title)
        #if os(iOS)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        #endif
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}

struct LiveTVSetupField: View {
    let title: LocalizedStringResource
    @Binding var text: String
    var isAddress = false
    var identifier = ""
    var example: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .settingsRowSecondary()
            TextField(text: $text, prompt: Text(verbatim: example ?? "")) { Text(title) }
                .font(.body)
                .frame(minHeight: minimumHeight)
                .textInputAutocapitalization(isAddress ? .never : .words)
                .autocorrectionDisabled(isAddress)
                .privacySensitive()
                .accessibilityIdentifier(identifier)
                .accessibilityLabel(Text(title))
                #if os(iOS)
                .keyboardType(isAddress ? .URL : .default)
                #endif
        }
    }

    private var minimumHeight: CGFloat {
        #if os(tvOS)
        64
        #else
        44
        #endif
    }
}

struct LiveTVGuideAddressEditor: View {
    @Binding var address: String
    let remove: () -> Void

    var body: some View {
        #if os(tvOS)
        HStack(alignment: .bottom, spacing: 24) {
            addressField
                .frame(maxWidth: .infinity)
            removeButton
                .frame(width: 320)
        }
        #else
        HStack(alignment: .bottom, spacing: 8) {
            addressField
            Button("Remove guide", systemImage: "minus.circle", role: .destructive, action: remove)
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .buttonStyle(.plain)
                .accessibilityIdentifier("live-tv-remove-guide")
        }
        #endif
    }

    private var addressField: some View {
        LiveTVSetupField(
            title: "XMLTV guide URL (optional)", text: $address, isAddress: true,
            example: "https://example.com/guide.xml"
        )
    }

    private var removeButton: some View {
        Button(action: remove) {
            LiveTVSetupActionLabel(title: "Remove guide", symbol: "minus.circle")
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .accessibilityIdentifier("live-tv-remove-guide")
    }
}

struct LiveTVGuideFields: View {
    @Binding var guides: [LiveTVPlaylistEditorModel.GuideAddress]
    #if os(tvOS)
    @FocusState private var focusedAction: RowAction?

    private enum RowAction: Hashable {
        case moveUp(UUID), moveDown(UUID)
    }
    #endif

    var body: some View {
        SettingsSectionGroup("Program guide") {
            ForEach($guides) { $guide in
                let id = guide.id
                let index = guides.firstIndex(where: { $0.id == id }) ?? 0
                VStack(alignment: .leading, spacing: 8) {
                    LiveTVGuideAddressEditor(address: $guide.address) {
                        guides.removeAll { $0.id == id }
                    }
                    if guides.count > 1 {
                        HStack(spacing: actionSpacing) {
                            Button {
                                move(id, by: -1)
                            } label: {
                                LiveTVSetupActionLabel(title: "Move up", symbol: "arrow.up")
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .disabled(index == 0)
                            .opacity(index == 0 ? 0.45 : 1)
                            #if os(tvOS)
                            .focused($focusedAction, equals: .moveUp(id))
                            #endif
                            .accessibilityIdentifier("live-tv-move-guide-up-\(index)")
                            .accessibilityLabel(Text("Move guide \(index + 1) up"))

                            Button {
                                move(id, by: 1)
                            } label: {
                                LiveTVSetupActionLabel(title: "Move down", symbol: "arrow.down")
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .disabled(index == guides.count - 1)
                            .opacity(index == guides.count - 1 ? 0.45 : 1)
                            #if os(tvOS)
                            .focused($focusedAction, equals: .moveDown(id))
                            #endif
                            .accessibilityIdentifier("live-tv-move-guide-down-\(index)")
                            .accessibilityLabel(Text("Move guide \(index + 1) down"))
                        }
                    }
                }
            }
            Button { guides.append(.init()) } label: {
                LiveTVSetupActionLabel(
                    title: guides.isEmpty ? "Add guide" : "Add another guide", symbol: "plus"
                )
            }
            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
            .disabled(guides.count >= 32)
            .accessibilityIdentifier("live-tv-add-guide")
        } footer: {
            Text("Optional XMLTV or .xml.gz. List preferred guides first.")
        }
    }

    private var actionSpacing: CGFloat {
        #if os(tvOS)
        16
        #else
        12
        #endif
    }

    private func move(_ id: UUID, by offset: Int) {
        guard let index = guides.firstIndex(where: { $0.id == id }),
              guides.indices.contains(index + offset) else { return }
        let target = index + offset
        guides.swapAt(index, target)
        #if os(tvOS)
        if offset < 0 {
            focusedAction = target == 0 ? .moveDown(id) : .moveUp(id)
        } else {
            focusedAction = target == guides.count - 1 ? .moveUp(id) : .moveDown(id)
        }
        #endif
    }
}

struct LiveTVSettingsPage<Content: View>: View {
    let title: LocalizedStringResource
    var sourceName: String? = nil
    @ViewBuilder let content: () -> Content
    #if os(tvOS)
    @Environment(\.settingsInWorkspace) private var inWorkspace
    @SettingsPageDismiss private var dismiss
    #endif

    var body: some View {
        #if os(tvOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Group {
                    if let sourceName { SettingsPageHeader(verbatim: sourceName) }
                    else { SettingsPageHeader(title) }
                }
                .environment(\.settingsPageBackButton, inWorkspace ? AnyView(
                    SettingsBackButton { dismiss() }
                        .accessibilityIdentifier("live-tv-settings-back")
                ) : nil)
                content()
                    .settingsPageEntryFocus()
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, inWorkspace ? 28 : PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
        .background { SettingsPageBackground() }
        #else
        SettingsPageScroll {
            content()
        }
        .navigationTitle(sourceName.map { Text(verbatim: $0) } ?? Text(title))
        #endif
    }
}
