#if os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

struct ExperimentalSettingsView: View {
    @Bindable var model: SonosIndicatorSettings
    @State private var address = ""
    @State private var connecting = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
                SettingsPageHeader("Experimental")
                SettingsSectionGroup(verbatim: "Sonos") {
                    if let speaker = model.indicators.speaker {
                        Button {
                            model.indicators = SonosIndicators()
                            address = ""
                        } label: {
                            LabeledContent("Remove speaker", value: speaker.room)
                        }
                        .settingsActionRow()
                        .settingsWorkspaceEntry()
                        .settingsSearchAnchor("sonos-speaker")
                    } else {
                        TextField("Speaker IP address", text: $address)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .disabled(connecting)
                            .settingsWorkspaceEntry()
                            .settingsSearchAnchor("sonos-speaker")
                            .onChange(of: address) { failure = nil }
                        Button("Connect") { connecting = true }
                            .settingsActionRow()
                            .disabled(connecting || address.isEmpty)
                    }
                    Toggle("Show volume and mute", isOn: $model.indicators.showVolume)
                        .accessibilityIdentifier("sonos-volume")
                        .settingsSearchAnchor("sonos-volume")
                    Toggle("Show audio format", isOn: $model.indicators.showFormat)
                        .accessibilityIdentifier("sonos-format")
                        .settingsSearchAnchor("sonos-format")
                } footer: {
                    if connecting {
                        ProgressView("Connecting…")
                    } else if let failure {
                        Text(failure)
                    } else {
                        Text("Show speaker changes during playback on this Apple TV. Leave off any indicators your TV already shows.")
                    }
                }
            }
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
        }
        .scrollClipDisabled()
        .task(id: connecting) {
            guard connecting else { return }
            defer { connecting = false }
            do {
                let reader = try SonosReader(address: address.trimmingCharacters(in: .whitespacesAndNewlines))
                let speaker = try await reader.speaker()
                try Task.checkCancellation()
                model.indicators.speaker = speaker
                failure = nil
            } catch where Task.isCancelled {
                return
            } catch URLError.badURL {
                failure = "Enter the speaker’s local IPv4 address."
            } catch {
                failure = "Couldn’t connect to Sonos. Check the address and local network access."
            }
        }
    }
}
#endif
