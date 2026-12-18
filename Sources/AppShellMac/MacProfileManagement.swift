#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacProfilesSettings: View {
    let session: MacSession
    @State private var adding = false
    @State private var managing = false
    @State private var plexSelection: (PlexHomeUser, Account)?

    var body: some View {
        Form {
            Section {
                MacProfilePicker()
                Button("Manage Profiles") { managing = true }.macSetting("manage-profiles")
                Button("Add Profile") { adding = true }.macSetting("add-profile")
            }
        }
        .disabled(session.player != nil || session.busy || !session.canManageProfiles)
        .sheet(isPresented: $adding) { MacNewProfile(session: session) }
        .sheet(isPresented: $managing, onDismiss: {
            guard let (user, account) = plexSelection else { return }
            plexSelection = nil
            do { try session.addPlexProfile(user, from: account) }
            catch { session.failure = "Couldn’t add this profile." }
        }) {
            MacProfileManagement(session: session) { plexSelection = ($0, $1) }
        }
    }
}

struct MacNewProfile: View {
    let session: MacSession
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String> = []
    @State private var kids = false

    var body: some View {
        VStack(alignment: .leading) {
            Text("Add Profile").font(.title2.bold())
            Form {
                TextField("Name", text: $name)
                Section {
                    Toggle(isOn: $kids) { Text(KidsProfileCopy.title) }
                } footer: { Text(KidsProfileCopy.explanation) }
                if !session.accounts.isEmpty {
                    Section("Servers") {
                        MacProfileAccounts(accounts: session.accounts, selected: $selected)
                    }
                }
            }
            .formStyle(.grouped).toggleStyle(MacSettingsSwitchStyle())
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    session.addProfile(named: name, sourceIDs: selected, kids: kids)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20).frame(width: 480, height: 400)
    }
}

private struct MacProfileAccounts: View {
    let accounts: [Account]
    @Binding var selected: Set<String>

    var body: some View {
        ForEach(accounts) { account in
            Toggle(isOn: Binding(get: { selected.contains(account.id) }, set: { enabled in
                if enabled { selected.insert(account.id) } else { selected.remove(account.id) }
            })) { Text(verbatim: "\(account.server.name) · \(account.userName)") }
        }
    }
}

struct MacProfileManagement: View {
    let session: MacSession
    let selectPlex: (PlexHomeUser, Account) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var model: ProfilesModel?
    @State private var selected: String?
    @State private var failed = false
    @State private var pin: PINAction?
    @State private var plex: Account?

    private enum PINAction: Int, Identifiable {
        case create, change, remove
        var id: Int { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Manage Profiles").font(.title2.bold())
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let model {
                let profiles = model.profilesByRecency.filter {
                    !$0.needsSetup && $0.pendingIdentityAccountIDs.isEmpty && (!$0.isLocked || $0.id == session.profileID)
                        && $0.plexHomeUserID == nil && $0.plexHomeUserBindings?.isEmpty != false
                }
                Form {
                    if let profile = profiles.first(where: { $0.id == (selected ?? session.profileID) }) {
                        Picker("Profile", selection: Binding(get: { profile.id }, set: { selected = $0 })) {
                            ForEach(profiles) { Text(verbatim: $0.name).tag($0.id) }
                        }
                        if let ids = model.storedActiveAccountIDs(for: profile.id) {
                            MacProfileAccess(session: session, profile: profile, membership: ids) { dismiss() }
                                .id(profile.id)
                        }
                    }
                    if !model.activeProfile.isKids {
                        Section {
                            if model.parentalPIN == nil {
                                Button { pin = .create } label: { Text(KidsProfileCopy.parentalPINCreate) }
                            } else {
                                Button { pin = .change } label: { Text(KidsProfileCopy.parentalPINChange) }
                                Button { pin = .remove } label: { Text(KidsProfileCopy.parentalPINRemove) }
                            }
                        } footer: { Text(KidsProfileCopy.parentalPINExplanation) }
                    }
                    let sources = session.accounts.filter { $0.server.provider == .plex }
                    if !sources.isEmpty {
                        Section("Plex Home") {
                            ForEach(sources) { account in
                                LabeledContent {
                                    Button("Add Profile") { plex = account }
                                } label: { Text(verbatim: account.server.name) }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .toggleStyle(MacSettingsSwitchStyle())
            }
            if failed { Text("Couldn’t open your accounts.") }
        }
        .padding(20).frame(width: 510, height: 480)
        .task { reload() }
        .sheet(item: $pin, onDismiss: reload) { action in
            MacProfilePIN(request: nil, editing: action != .create, removing: action == .remove, parental: true)
                .environment(session)
        }
        .sheet(item: $plex) { account in
            MacPlexProfilePicker(account: account, session: session) { user in
                selectPlex(user, account)
                plex = nil
                dismiss()
            }
        }
    }

    private func reload() {
        do { model = try session.managementModel() }
        catch { model = nil; failed = true }
    }
}

private struct MacProfileAccess: View {
    let session: MacSession
    let profile: Profile
    let membership: [String]
    let done: () -> Void
    @State private var selected: Set<String>
    @State private var kids: Bool
    @State private var access: HomeLibraryVisibilityModel?
    @State private var libraryChanges: [String: Bool] = [:]
    @State private var failed = false

    init(session: MacSession, profile: Profile, membership: [String], done: @escaping () -> Void) {
        self.session = session
        self.profile = profile
        self.membership = membership
        self.done = done
        _selected = State(initialValue: Set(membership))
        _kids = State(initialValue: profile.isKids)
    }

    var body: some View {
        Section {
            Toggle(isOn: $kids) { Text(KidsProfileCopy.title) }
                .disabled(!kids && !session.roster.contains { !$0.isKids && $0.id != profile.id })
        } footer: { Text(KidsProfileCopy.explanation) }
        Section("Servers") {
            MacProfileAccounts(accounts: session.accounts, selected: $selected)
                .task { access = session.libraryAccess(for: profile) }
        }
        let sources = session.accounts.filter { selected.contains($0.id) }
        if let access {
            ForEach(sources) { account in
                if let owner = session.library?.source(account.id), !owner.accountLibraries.isEmpty {
                    Section {
                        ForEach(owner.accountLibraries) { entry in
                            Toggle(isOn: Binding(get: { libraryChanges[entry.key] ?? access.isEnabled(entry.key) },
                                                 set: { libraryChanges[entry.key] = $0 })) {
                                entry.library.displayName
                            }
                        }
                    } header: { Text(verbatim: account.server.name) }
                }
            }
        }
        Section {
            if failed { Text("Couldn’t save this profile.") }
            Button("Save") {
                do {
                    let changes = libraryChanges.filter { key, _ in selected.contains { key.hasPrefix("\($0):") } }
                    try session.saveAccess(profile, membership: membership, selected: selected, kids: kids,
                                           libraryChanges: changes)
                    done()
                } catch { failed = true }
            }
            .disabled(selected == Set(membership) && kids == profile.isKids && libraryChanges.isEmpty)
        }
    }
}

private struct MacPlexProfilePicker: View {
    let account: Account
    let session: MacSession
    let select: (PlexHomeUser) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var users: [PlexHomeUser]?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack {
            Text("Plex Home").font(.title2.bold())
            if failed {
                Text("Couldn’t load profiles.")
                Button("Retry") { retry += 1 }
            } else if let users {
                if users.isEmpty { Text("No other profiles.") }
                List(users) { user in
                    Button {
                        do { try select(user) } catch { failed = true }
                    } label: {
                        HStack {
                            Text(verbatim: user.name)
                            Spacer()
                            if user.requiresPIN { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
                        }.contentShape(.rect)
                    }.buttonStyle(.plain)
                }
            } else { ProgressView() }
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(20).frame(width: 360, height: 320)
        .task(id: retry) {
            failed = false
            guard let store = session.store, session.canManageProfiles else { failed = true; return }
            do {
                users = try await session.plexHome.users(for: account, store: store)
                    .filter { !$0.isAdmin && $0.pinRequirementVerified == true }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
#endif
