#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacSourcesSettings: View {
    let session: MacSession
    var searchTarget: String?
    @State private var managing = false

    private var canEdit: Bool {
        session.canManageProfiles && session.store != nil && !session.busy && session.player == nil &&
            !session.choosingServer && !session.importing && !session.cloud.status.isRecovering
    }

    var body: some View {
        Form {
            if session.canManageProfiles {
                if let library = session.library {
                    Section {
                        ForEach([library] + library.additional, id: \.account.id) { owner in
                            MacSourceRow(session: session, library: library, owner: owner, searchTarget: searchTarget)
                        }
                    }
                    .macSetting("profile-library-inclusion")
                }
                Section {
                    Button {
                        guard canEdit else { return }
                        session.serverSheet = .settings
                    } label: {
                        MacSourceAction(title: SettingsCopy.addSource, symbol: "plus.circle")
                    }
                    .macSetting("sources-add-source")
                    if session.activeProfile?.isKids == false {
                        Button {
                            guard canEdit else { return }
                            managing = true
                        } label: {
                            MacSourceAction(title: "Manage Profiles", symbol: "person.2")
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(!canEdit)
        .modifier(MacManageProfilesSheet(session: session, managing: $managing))
    }
}

private struct MacSourceAction: View {
    let title: LocalizedStringResource
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
            Text(title)
        }
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct MacSourceRow: View {
    let session: MacSession
    let library: MacLibrary
    let owner: MacLibrary
    let searchTarget: String?
    @State private var expanded = false
    @State private var rename: Rename?
    @State private var failed = false

    private struct Rename: Identifiable {
        let household: MacHousehold
        let account: Account
        let name: String
        var id: String { account.id }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            MacSourceLibraries(library: library, owner: owner)
                .toggleStyle(MacSettingsSwitchStyle())
                .padding(.leading, 52)
            Button {
                do {
                    guard session.library === library, library.source(owner.account.id) === owner else {
                        throw AppError.accessRestricted
                    }
                    rename = Rename(household: try MacHousehold(session: session), account: owner.account,
                                    name: owner.sourceName)
                    failed = false
                } catch { failed = true }
            } label: {
                MacSourceAction(title: "Rename source", symbol: "pencil")
            }
            .buttonStyle(.plain)
            .padding(.leading, 52)
            .accessibilityHint(Text(verbatim: owner.sourceLabel))
            if failed { Text("Couldn’t update this source. Reopen Sources and try again.") }
        } label: {
            HStack(spacing: 12) {
                MacProviderMark(kind: owner.provider.kind).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: owner.sourceName).font(.headline)
                    Text(verbatim: "\(owner.account.server.provider.displayName) · \(owner.account.userName)")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
        .disclosureGroupStyle(MacSettingsDisclosureStyle())
        .onChange(of: searchTarget, initial: true) { _, target in
            if target == "mac-rename-source" || target == "profile-library-inclusion" { expanded = true }
        }
        .sheet(item: $rename) { edit in
            MacSourceNameEditor(name: edit.name) { name in
                try edit.household.renameSource(edit.account, to: name, in: session)
            }
            .macSheetSurface(settings: true)
            .macAppearance(session.appearance)
        }
    }
}
#endif
