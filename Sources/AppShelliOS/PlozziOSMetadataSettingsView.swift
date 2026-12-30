#if os(iOS)
import CoreModels
import CoreUI
import FeatureSettings
import SharedRendering
import SwiftUI

/// Native iPhone/iPad Metadata settings, styled like every other `PlozziOS…`
/// settings page (`Form` + `SettingsSectionGroup` + `.settingsPageSurface()`)
/// rather than the tvOS glass-panel `MetadataSettingsDetailView`. Drives the same
/// household-wide models (provider order, cache budgets, TMDB key) through the
/// shared `MetadataProviderListLogic`, so behaviour matches tvOS exactly.
struct PlozziOSMetadataSettingsView: View {
    let appModel: PlozziOSAppModel
    let deps: MetadataSettingsDependencies
    var returnsToArtwork = false
    @Environment(\.dismiss) private var dismiss

    @State private var showDiagnostics = false

    private var providers: MetadataProviderSettingsModel { deps.providers }
    private var tmdbKey: TMDBUserKeyModel { deps.tmdbKey }

    var body: some View {
        Form {
            Text("Shared by all profiles.")
                .font(.footnote)
                .plozzForeground(.secondary)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            providersSection
            if providers.settings.orderMode == .custom {
                prioritySection
            }
            SettingsSectionGroup {
                if returnsToArtwork {
                    Button {
                        dismiss()
                    } label: {
                        HStack {
                            Text("Artwork")
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("metadata-artwork-preferences")
                } else {
                    SettingsPageLink {
                        PlozziOSArtworkSettingsView(
                            appModel: appModel, cardStyle: appModel.settings.cardStyle,
                            canManageProviders: true, returnsToMetadata: true
                        )
                    } label: {
                        SettingsDisclosureLabel { Text("Artwork") }
                    }
                    .settingsActionRow()
                    .accessibilityIdentifier("metadata-artwork-preferences")
                }
            }
            tmdbSection
            if FanartKeyEditor.available {
                SettingsSectionGroup("Fanart.tv") { FanartKeyEditor() }
            }
            diagnosticsSection
        }
        .settingsPageSurface()
        .navigationTitle("Metadata Providers")
        .navigationDestination(isPresented: $showDiagnostics) {
            PlozziOSMetadataDiagnosticsView(deps: deps)
        }
    }

    // MARK: Providers

    private var sections: MetadataProviderListLogic.Sections {
        MetadataProviderListLogic.sections(
            settings: providers.settings,
            baselineOrder: deps.baselineOrder,
            baselineDisabled: deps.baselineDisabled
        )
    }

    private var orderModeBinding: Binding<MetadataProviderOrderMode> {
        Binding(
            get: { providers.settings.orderMode },
            set: { mode in
                providers.settings = MetadataProviderListLogic.settings(
                    providers.settings,
                    selecting: mode,
                    baselineOrder: deps.baselineOrder,
                    baselineDisabled: deps.baselineDisabled
                )
            }
        )
    }

    @ViewBuilder
    private var providersSection: some View {
        SettingsSectionGroup("Providers") {
            Picker("Order", selection: orderModeBinding) {
                ForEach(MetadataProviderOrderMode.allCases, id: \.self) { mode in
                    Text(orderModeTitle(mode)).tag(mode)
                }
            }
            .settingsMenuPicker()
            .settingsSearchAnchor(
                "metadata-order-mode",
                fallbackFor: providers.settings.orderMode == .custom
                    ? [] : ["metadata-provider-priority-enabled"]
            )
        } footer: {
            if providers.settings.orderMode == .recommended {
                Text("Plozz picks the best source for each field automatically.")
            }
        }
        .settingsSearchGroup(
            providers.settings.orderMode == .custom
                ? ["metadata-order-mode"] : ["metadata-order-mode", "metadata-provider-priority-enabled"]
        )
    }

    @ViewBuilder
    private var prioritySection: some View {
        SettingsSectionGroup("Priority") {
            LiftableReorderList(
                sections: sections,
                disabledSectionTitle: "Disabled",
                disabledPlaceholder: "Drag a provider here to turn it off",
                isLifting: .constant(false),
                visibilityActions: .enableDisable,
                row: { .init(title: Text(displayName($0))) },
                onChange: { providers.settings.setLists(enabled: $0.enabled, disabled: $0.disabled) }
            )
            .settingsSearchAnchor("metadata-provider-priority-enabled")
            .settingsRowInsets(horizontal: 12, vertical: 6)
        } footer: {
            Text("Drag to reorder, or touch and hold a provider for options.")
        }
        .settingsSearchGroup(["metadata-provider-priority-enabled"])
    }

    private func orderModeTitle(_ mode: MetadataProviderOrderMode) -> String {
        switch mode {
        case .recommended: "Recommended"
        case .custom: "Custom"
        }
    }

    // MARK: TMDB bring-your-own-key

    private var draftKeyBinding: Binding<String> {
        Binding(get: { tmdbKey.draftKey }, set: { tmdbKey.draftKey = $0 })
    }

    @ViewBuilder
    private var tmdbSection: some View {
        SettingsSectionGroup("Optional: Use your own TMDB key") {
            if tmdbKey.isConfigured {
                Label("A TMDB key is saved on this device.", systemImage: "checkmark.seal")
                    .font(.callout)
                    .plozzForeground(.secondary)
            }

            SettingsInputRow("TMDB v4 API Read Access Token") {
                SecureField("TMDB v4 API Read Access Token", text: draftKeyBinding)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            tmdbStatusRow

            if let storageError = tmdbKey.storageErrorMessage {
                Label(storageError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
            }

            Button {
                Task { await tmdbKey.saveDraft() }
            } label: {
                Label(tmdbKey.isConfigured ? "Replace Key" : "Save Key", systemImage: "square.and.arrow.down")
            }
            .settingsActionRow()
            .disabled(!tmdbKey.canSaveDraft)

            Button {
                Task { await tmdbKey.verify() }
            } label: {
                Label("Verify Key", systemImage: "checkmark.shield")
            }
            .settingsActionRow()
            .disabled((!tmdbKey.canSaveDraft && !tmdbKey.isConfigured) || tmdbKey.verifyState == .verifying)

            if tmdbKey.isConfigured {
                Button(role: .destructive) {
                    Task { await tmdbKey.remove() }
                } label: {
                    Label("Remove Key", systemImage: "trash")
                }
                .settingsActionRow()
            }
        }
    }

    @ViewBuilder
    private var tmdbStatusRow: some View {
        switch tmdbKey.verifyState {
        case .idle:
            EmptyView()
        case .verifying:
            Label("Checking…", systemImage: "hourglass")
                .font(.callout).plozzForeground(.secondary)
        case .valid:
            Label("Key verified — TMDB authenticated successfully.", systemImage: "checkmark.circle.fill")
                .font(.callout).foregroundStyle(.green)
        case .invalid:
            Label("TMDB rejected this key. Check the token and try again.", systemImage: "xmark.octagon.fill")
                .font(.callout).foregroundStyle(.red)
        case .unreachable:
            Label("Couldn't reach TMDB to check the key. Try again in a moment.", systemImage: "wifi.exclamationmark")
                .font(.callout).foregroundStyle(.orange)
        }
    }

    // MARK: Diagnostics

    @ViewBuilder
    private var diagnosticsSection: some View {
        SettingsSectionGroup {
            Button {
                showDiagnostics = true
            } label: {
                HStack {
                    Label("Diagnostics", systemImage: "chart.bar.xaxis")
                    Spacer()
                    Text("Cache and provider health")
                        .font(.subheadline)
                        .plozzForeground(.secondary)
                    Image(systemName: "chevron.forward")
                        .font(.caption.weight(.semibold))
                        .plozzForeground(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .settingsActionRow()
        }
    }

    private func displayName(_ source: MetadataSource) -> String {
        MetadataSourceAttribution.for(source)?.name ?? source.rawValue.capitalized
    }
}
#endif
