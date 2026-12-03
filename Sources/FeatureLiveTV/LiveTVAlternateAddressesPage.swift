import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVAlternateAddressesPage: View {
    let model: LiveTVAlternateAddressesModel
    let accountID: String
    let sourceName: String
    var canManage: @MainActor () -> Bool = { true }
    @State private var address = ""

    var body: some View {
        LiveTVSettingsPage(title: "Alternate server addresses", sourceName: sourceName) {
            let addresses = model.alternateAddresses(accountID: accountID) ?? []
            let canAdd = !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && addresses.count < LiveTVAlternateAddressesModel.maximumAlternateAddresses
            if !addresses.isEmpty {
                SavedAlternateAddresses(addresses: addresses) { selected in
                    guard canManage() else { return false }
                    return model.remove(selected, accountID: accountID)
                }
                .id(accountID)
            }
            SettingsSectionGroup("Add an address") {
                TextField("Server address", text: $address, prompt: Text(verbatim: "https://tv.example.com"))
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                    .settingsSignInFields()
                    .privacySensitive()
                    .accessibilityLabel(Text("Server address"))
                    .accessibilityIdentifier("live-tv-alternate-address-input")
                Button("Add") {
                    guard canManage() else { return }
                    if model.add(address, accountID: accountID) { address = "" }
                }
                .settingsActionRow()
                .disabled(!canAdd)
                .opacity(canAdd ? 1 : 0.45)
                .accessibilityIdentifier("live-tv-add-alternate-address")
                if let issue = model.issue { Text(issue.message) }
            } footer: {
                Text("Plozz prefers the address that responds quickest and tries another if it can’t connect.")
            }
        }
        .onAppear {
            model.clearIssue()
            model.refresh()
        }
    }
}

private struct SavedAlternateAddresses: View {
    let addresses: [URL]
    let remove: (Set<URL>) -> Bool
    @State private var isSelecting = false
    @State private var selected: Set<URL> = []
    @State private var confirmsRemoval = false

    var body: some View {
        SettingsSectionGroup("Saved addresses", accessory: {
            Button {
                selected.removeAll()
                isSelecting.toggle()
            } label: {
                if isSelecting { Text("Cancel") } else { Text("Select") }
            }
            .plozzInlineActionButton()
            .accessibilityIdentifier("live-tv-select-alternate-addresses")
        }) {
            ForEach(addresses, id: \.self) { url in
                let title = Text(verbatim: url.absoluteString)
                if isSelecting {
                    let checked = selected.contains(url)
                    Button {
                        if checked { selected.remove(url) } else { selected.insert(url) }
                    } label: {
                        Label {
                            title
                        } icon: {
                            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    .settingsActionRow()
                    .privacySensitive()
                    .accessibilityAddTraits(checked ? .isSelected : [])
                } else {
                    title.privacySensitive()
                }
            }
            if isSelecting {
                Button(role: .destructive) { confirmsRemoval = true } label: {
                    Label("Remove selected", systemImage: "trash")
                }
                .settingsActionRow()
                .disabled(selected.isEmpty)
                .opacity(selected.isEmpty ? 0.45 : 1)
                .accessibilityIdentifier("live-tv-remove-alternate-addresses")
                .confirmationDialog(
                    selected.count == 1 ? Text("Remove this address?") : Text("Remove \(selected.count) addresses?"),
                    isPresented: $confirmsRemoval, titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) {
                        if remove(selected) {
                            isSelecting = false
                            selected.removeAll()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
            }
        }
        .onChange(of: addresses) { _, latest in
            selected.formIntersection(latest)
            if selected.isEmpty { confirmsRemoval = false }
        }
    }
}
