#if canImport(SwiftUI)
import CoreUI
import CoreModels
import SwiftUI

public struct DiagnosticsInfoButton: View {
    @State private var showsInformation = false

    public init() {}

    public var body: some View {
        Button {
            showsInformation = true
        } label: {
            Label("About Diagnostic Sharing", systemImage: "info")
        }
        .plozzInlineActionButton(iconOnly: true)
        .accessibilityIdentifier("diagnostics-information-button")
        .plozzSheet(isPresented: $showsInformation) {
            DiagnosticsInformationView()
        }
    }
}

struct DiagnosticsInformationView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Automatic Reports").font(.headline)
                        Text(SettingsCopy.automaticDiagnostics)
                        Text(SettingsCopy.automaticDiagnosticsExclusions)
                        Text(SettingsCopy.sharingChoice)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Manual Reports").font(.headline)
                        Text(SettingsCopy.manualDiagnostics)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Community Insights").font(.headline)
                        Text(SettingsCopy.publicInsights)
                        Text(SettingsCopy.activeCounts)
                        if let preview = CommunityInsights.shared.preview {
                            Text(verbatim: preview).font(.body.monospaced())
                        } else {
                            Text(SettingsCopy.emptyCounts)
                        }
                    }
                    PrivacyPolicyLink()
                        .plozzActionButton(role: .secondary)
                }
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .padding(24)
                .frame(maxWidth: 900, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("Diagnostic Sharing")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
#endif
