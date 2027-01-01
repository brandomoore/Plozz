import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVExtraGuidesPage: View {
    let model: LiveTVExtraGuidesModel
    let accountID: String
    let sourceName: String
    var canManage: @MainActor () -> Bool = { true }
    @State private var address = ""
    #if os(tvOS)
    @FocusState private var focusedAction: RowAction?

    private enum RowAction: Hashable {
        case moveUp(URL), moveDown(URL), remove(URL)
    }
    #endif

    var body: some View {
        LiveTVSettingsPage(title: "Extra Guides", sourceName: sourceName) {
            let entries = model.entries(accountID: accountID) ?? []
            let canAdd = !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && entries.count < LiveTVExtraGuidesModel.maximumGuides
            if !entries.isEmpty {
                SettingsSectionGroup("Guides") {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                if entries.count > 1 {
                                    Text(verbatim: "\(index + 1).")
                                        .font(.headline.monospacedDigit())
                                        .settingsRowSecondary()
                                }
                                Text(verbatim: entry.displayAddress)
                                    .lineLimit(2)
                                    .privacySensitive()
                            }
                            status(of: entry)
                                .font(.caption)
                                .settingsRowSecondary()
                            if entries.count > 1 {
                                HStack(spacing: actionSpacing) {
                                    Button {
                                        move(entry.url, direction: .up)
                                    } label: {
                                        LiveTVSetupActionLabel(title: "Move up", symbol: "arrow.up")
                                    }
                                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                    .disabled(index == 0)
                                    .opacity(index == 0 ? 0.45 : 1)
                                    #if os(tvOS)
                                    .focused($focusedAction, equals: .moveUp(entry.url))
                                    #endif
                                    .accessibilityIdentifier("live-tv-move-extra-guide-up-\(index)")
                                    .accessibilityLabel(Text("Move guide \(index + 1) up, \(entry.displayAddress)"))

                                    Button {
                                        move(entry.url, direction: .down)
                                    } label: {
                                        LiveTVSetupActionLabel(title: "Move down", symbol: "arrow.down")
                                    }
                                    .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                                    .disabled(index == entries.count - 1)
                                    .opacity(index == entries.count - 1 ? 0.45 : 1)
                                    #if os(tvOS)
                                    .focused($focusedAction, equals: .moveDown(entry.url))
                                    #endif
                                    .accessibilityIdentifier("live-tv-move-extra-guide-down-\(index)")
                                    .accessibilityLabel(Text("Move guide \(index + 1) down, \(entry.displayAddress)"))
                                }
                            }
                            Button(role: .destructive) {
                                guard canManage() else { return }
                                model.remove(entry.url, accountID: accountID)
                            } label: {
                                LiveTVSetupActionLabel(title: "Remove guide", symbol: "minus.circle")
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            #if os(tvOS)
                            .focused($focusedAction, equals: .remove(entry.url))
                            #endif
                            .accessibilityIdentifier("live-tv-remove-extra-guide-\(index)")
                            .accessibilityLabel(Text("Remove guide \(index + 1), \(entry.displayAddress)"))
                        }
                    }
                } footer: {
                    if entries.count > 1 {
                        Text("Guides are tried from top to bottom. Higher guides take priority when more than one covers a channel.")
                    } else {
                        Text("Guides are tried from top to bottom to fill channels your provider's guide misses.")
                    }
                }
            }
            SettingsSectionGroup("Add a guide") {
                LiveTVSetupField(
                    title: "XMLTV guide URL", text: $address, isAddress: true,
                    identifier: "live-tv-extra-guide-address", example: "https://example.com/guide.xml.gz"
                )
                Button {
                    guard canManage() else { return }
                    if model.add(address: address, accountID: accountID) { address = "" }
                } label: {
                    LiveTVSetupActionLabel(title: "Add guide", symbol: "plus")
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .disabled(!canAdd)
                .opacity(canAdd ? 1 : 0.45)
                .accessibilityIdentifier("live-tv-add-extra-guide")
                if let issue = model.issue { Text(issue.message) }
            } footer: {
                Text("Listings from these guides fill channels your provider's guide doesn't cover. XMLTV or .xml.gz.")
            }
        }
        .onAppear {
            model.clearIssue()
            model.refresh()
        }
    }

    private var actionSpacing: CGFloat {
        #if os(tvOS)
        16
        #else
        12
        #endif
    }

    private func move(_ url: URL, direction: LiveTVExtraGuidesModel.MoveDirection) {
        guard canManage() else { return }
        guard model.move(url, direction: direction, accountID: accountID) else { return }
        #if os(tvOS)
        let updated = model.entries(accountID: accountID) ?? []
        guard let newIndex = updated.firstIndex(where: { $0.url == url }) else { return }
        switch direction {
        case .up:
            focusedAction = newIndex == 0 ? .moveDown(url) : .moveUp(url)
        case .down:
            focusedAction = newIndex == updated.count - 1 ? .moveUp(url) : .moveDown(url)
        }
        #endif
    }

    @ViewBuilder
    private func status(of entry: LiveTVExtraGuidesModel.Entry) -> some View {
        if entry.couldNotLoad {
            Text("Couldn't load")
        } else if let date = entry.loadedAt {
            if let count = entry.channelCount {
                Text(
                    "Loaded \(date, format: .dateTime.month().day().hour().minute()) · \(count) channels",
                    comment: "Status of a supplemental XMLTV guide. The first argument is when the guide last loaded, followed by the number of channels it contained."
                )
            } else {
                Text("Loaded \(date, format: .dateTime.month().day().hour().minute())")
            }
        } else {
            Text("Not loaded yet")
        }
    }
}
