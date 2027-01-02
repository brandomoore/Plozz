#if os(tvOS)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

struct ExperimentalSettingsView: View {
    @Bindable var model: SonosIndicatorSettings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsFormMetrics.controlSpacing) {
                SettingsPageHeader("Experimental")
                SettingsSectionGroup(verbatim: "Sonos") {
                    SettingsPageLink {
                        SonosSpeakerPicker(model: model)
                    } label: {
                        SettingsDisclosureLabel {
                            Text("Speaker")
                        } value: {
                            if let speaker = model.indicators.speaker {
                                Text(verbatim: speaker.room)
                            } else {
                                Text("None")
                            }
                        }
                    }
                    .settingsActionRow()
                    .settingsWorkspaceEntry()
                    .accessibilityIdentifier("sonos-speaker")
                    .settingsSearchAnchor("sonos-speaker")
                    Toggle("Show volume and mute", isOn: $model.indicators.showVolume)
                        .accessibilityIdentifier("sonos-volume")
                        .settingsSearchAnchor("sonos-volume")
                    Toggle("Show audio format", isOn: $model.indicators.showFormat)
                        .accessibilityIdentifier("sonos-format")
                        .settingsSearchAnchor("sonos-format")
                } footer: {
                    Text("Show speaker changes during playback on this Apple TV. Leave off any indicators your TV already shows.")
                }
            }
            .padding(.horizontal, SettingsFormMetrics.pageInset)
            .padding(.bottom, SettingsFormMetrics.pageBottomInset)
        }
        .scrollClipDisabled()
    }
}

private struct SonosSpeakerPicker: View {
    let model: SonosIndicatorSettings
    @SettingsPageDismiss private var dismiss
    @Environment(\.settingsPageContext) private var page
    @State private var nearby: [SonosSpeaker] = []
    @State private var searching = true
    @State private var address = ""
    @State private var connecting = false
    @State private var failure: LocalizedStringResource?

    var body: some View {
        GroupedSettingsPage(title: "Speaker", backIdentifier: "sonos-speaker-back") {
            SettingsSectionGroup("Nearby") {
                ForEach(nearby, id: \.id) { speaker in
                    SettingsCheckableRow(
                        title: Text(verbatim: speaker.room),
                        subtitle: Text(verbatim: speaker.modelName ?? speaker.address),
                        isChecked: speaker.id == model.indicators.speaker?.id,
                        isEnabled: !connecting, usesGroupInsets: true
                    ) {
                        select(speaker)
                    }
                }
                if nearby.isEmpty {
                    if searching {
                        ProgressView("Looking for speakers…")
                    } else {
                        Text("No Sonos TV speakers found.")
                    }
                }
            }
            SettingsSectionGroup("Connect manually") {
                TextField("Speaker IP address", text: $address)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .disabled(connecting)
                    .onChange(of: address) { failure = nil }
                Button("Connect") { connecting = true }
                    .settingsActionRow()
                    .disabled(connecting || address.isEmpty)
            } footer: {
                if connecting {
                    ProgressView("Connecting…")
                } else if let failure {
                    Text(failure)
                }
            }
            if let speaker = model.indicators.speaker {
                SettingsSectionGroup {
                    Button {
                        model.indicators = SonosIndicators()
                        dismiss()
                    } label: {
                        LabeledContent("Remove speaker", value: speaker.room)
                    }
                    .settingsActionRow()
                    .disabled(connecting)
                }
            }
        }
        .task(id: page?.isCurrent) {
            guard page?.isCurrent != false else { return }
            nearby = []
            searching = true
            for await speaker in SonosDiscovery.speakers() {
                guard !Task.isCancelled else { return }
                nearby.append(speaker)
                nearby.sort { $0.room.localizedStandardCompare($1.room) == .orderedAscending }
            }
            if !Task.isCancelled { searching = false }
        }
        .task(id: connecting && page?.isCurrent != false) {
            guard connecting, page?.isCurrent != false else { return }
            defer { connecting = false }
            do {
                let reader = try SonosReader(address: address.trimmingCharacters(in: .whitespacesAndNewlines))
                let speaker = try await reader.speaker()
                try Task.checkCancellation()
                select(speaker)
            } catch where Task.isCancelled {
                return
            } catch URLError.badURL {
                failure = "Enter the speaker’s local IPv4 address."
            } catch {
                failure = "Couldn’t connect to Sonos. Check the address and local network access."
            }
        }
    }

    private func select(_ speaker: SonosSpeaker) {
        model.indicators.speaker = speaker
        dismiss()
    }
}
#endif
