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
            if !addresses.isEmpty {
                SettingsSectionGroup("Saved addresses") {
                    ForEach(addresses, id: \.absoluteString) { url in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: url.absoluteString)
                                .lineLimit(2)
                                .privacySensitive()
                            Button(role: .destructive) {
                                guard canManage() else { return }
                                model.remove(url, accountID: accountID)
                            } label: {
                                LiveTVSetupActionLabel(title: "Remove server address", symbol: "minus.circle")
                            }
                            .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                            .accessibilityIdentifier("live-tv-remove-alternate-address")
                        }
                    }
                }
            }
            SettingsSectionGroup("Add an address") {
                LiveTVSetupField(
                    title: "Server address", text: $address, isAddress: true,
                    identifier: "live-tv-alternate-address-input", example: "https://tv2.example.com"
                )
                Button {
                    guard canManage() else { return }
                    if model.add(address, accountID: accountID) { address = "" }
                } label: {
                    LiveTVSetupActionLabel(title: "Add server address", symbol: "plus")
                }
                .buttonStyle(SettingsFocusButtonStyle(size: .contained))
                .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || addresses.count >= LiveTVAlternateAddressesModel.maximumAlternateAddresses)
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
