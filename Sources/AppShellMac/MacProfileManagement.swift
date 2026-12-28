#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacProfilesSettings: View {
    let session: MacSession
    @State private var adding = false
    @State private var managing = false

    var body: some View {
        Form {
            Section {
                if session.selectableProfiles.count > 1 { MacProfilePicker() }
                if session.canManageProfiles {
                    Button("Manage Profiles") { managing = true }.macSetting("manage-profiles")
                    Button("Add Profile") { adding = true }.macSetting("add-profile")
                } else if session.canEditOwnPlexAppearance {
                    Button("Edit Profile") { managing = true }
                }
            }
        }
        .disabled(session.player != nil || session.busy || session.switchingProfile)
        .sheet(isPresented: $adding) { MacNewProfile(session: session) }
        .modifier(MacManageProfilesSheet(session: session, managing: $managing))
    }
}

struct MacManageProfilesSheet: ViewModifier {
    let session: MacSession
    @Binding var managing: Bool
    @State private var plexSelection: (PlexHomeUser, Account, MacViewer)?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $managing, onDismiss: {
            guard let (user, account, viewer) = plexSelection else { return }
            plexSelection = nil
            guard session.viewer === viewer else { return }
            do { try session.addPlexProfile(user, from: account) }
            catch { session.failure = "Couldn’t add this profile." }
        }) {
            MacProfileManagement(session: session) { user, account in
                if let viewer = session.viewer { plexSelection = (user, account, viewer) }
            }
            .macSheetSurface(settings: true)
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
                        ForEach(session.accounts) { account in
                            MacProfileAccount(account: account, selected: $selected)
                        }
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
            .macPageControl()
        }
        .padding(20).frame(width: 480, height: 400)
    }
}

private struct MacProfileAccount: View {
    let account: Account
    var profile: Profile?
    @Binding var selected: Set<String>

    var body: some View {
        Toggle(isOn: Binding(get: { selected.contains(account.id) }, set: { enabled in
            if enabled { selected.insert(account.id) } else { selected.remove(account.id) }
        })) { Text(verbatim: "\(profile?.sourceDisplayName(for: account) ?? account.server.name) · \(account.userName)") }
    }
}

private extension View {
    // Keep each switch in its own reusable list row, even within a group.
    func profileAccessRow(first: Bool = true, last: Bool = true) -> some View {
        let top = first ? CardGeometry.contentRadius : 0
        let bottom = last ? CardGeometry.contentRadius : 0
        return padding(.horizontal, 12)
            .frame(minHeight: 40)
            .overlay(alignment: .bottom) { if !last { Divider().padding(.horizontal, 12) } }
            .background(.quinary, in: .rect(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                             bottomTrailingRadius: bottom, topTrailingRadius: top))
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
    }
}

struct MacProfileManagement: View {
    let session: MacSession
    let selectPlex: (PlexHomeUser, Account) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var household: MacHousehold?
    @State private var selected: String?
    @State private var failed = false
    @State private var pin: PINAction?
    @State private var plex: Account?

    private enum PINAction: Int, Identifiable {
        case create, change, remove
        var id: Int { rawValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let household, session.viewer === household.viewer, !session.switchingProfile,
               let profile = household.profiles.first(where: { $0.id == (selected ?? session.profileID) }),
               let edit = try? household.edit(profile) {
                HStack(spacing: 12) {
                    Text(session.canManageProfiles ? "Manage Profiles" : "Edit Profile")
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if household.profiles.count > 1 {
                        Picker("Profile", selection: Binding(get: { profile.id }, set: { selected = $0 })) {
                            ForEach(household.profiles) { profile in
                                Label { Text(verbatim: profile.name) } icon: {
                                    MacProfileAvatar.menuImage(for: profile, photo: session.portraits[profile])
                                }.tag(profile.id)
                            }
                        }
                        .labelsHidden().frame(maxWidth: 200, alignment: .trailing)
                        .disabled(session.player != nil || session.busy)
                    }
                }
                .controlSize(.large)
                MacProfileDraft(session: session, edit: edit, accounts: household.accounts) {
                    if household.managesHousehold, session.activeProfile?.isKids == false {
                        Section {
                            VStack(alignment: .leading, spacing: 6) {
                                if !household.hasParentalPIN {
                                    Button { pin = .create } label: { Text(KidsProfileCopy.parentalPINCreate) }
                                } else {
                                    Button { pin = .change } label: { Text(KidsProfileCopy.parentalPINChange) }
                                    Button { pin = .remove } label: { Text(KidsProfileCopy.parentalPINRemove) }
                                }
                                MacProfileExplanation(text: KidsProfileCopy.parentalPINExplanation)
                            }
                            .buttonStyle(.bordered)
                            .padding(.vertical, 10)
                            .profileAccessRow()
                            .padding(.top, 12)
                        }
                    }
                    let sources = household.accounts.filter { $0.server.provider == .plex }
                    if household.managesHousehold, !sources.isEmpty {
                        Section("Plex Home") {
                            ForEach(sources) { account in
                                LabeledContent {
                                    Button("Add Profile") { plex = account }
                                } label: { Text(verbatim: session.activeProfile?.sourceDisplayName(for: account) ?? account.server.name) }
                            }
                        }
                    }
                }
                // Scope the draft and PIN proof above the list, not to its reusable rows.
                .id(profile.id)
                .id(ObjectIdentifier(household))
            } else {
                if failed { Text("Couldn’t open your accounts.") }
                else { ProgressView() }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                    .macPageControl()
            }
        }
        .padding(20).frame(width: 510, height: 560)
        .task { reload() }
        .onChange(of: session.viewer.map(ObjectIdentifier.init)) { _, _ in dismiss() }
        .sheet(item: $pin, onDismiss: reload) { action in
            MacProfilePIN(request: nil, editing: action != .create, removing: action == .remove, parental: true)
                .environment(session)
        }
        .sheet(item: $plex) { account in
            if let household {
                MacPlexProfilePicker(account: account, session: session, household: household) { user in
                    try household.validate(in: session)
                    selectPlex(user, account)
                    plex = nil
                    dismiss()
                }
            }
        }
    }

    private func reload() {
        do {
            household = try MacHousehold(session: session)
            failed = false
        } catch { household = nil; failed = true }
    }
}

// AppKit list footers have a fixed height, even when the explanation wraps.
private struct MacProfileExplanation: View {
    let text: LocalizedStringResource

    var body: some View {
        Text(text)
            .font(.subheadline).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .listRowSeparator(.hidden, edges: .top)
            .padding(.bottom, 4)
    }
}

private struct MacProfileUnlock: View {
    let session: MacSession
    @Binding var edit: MacHousehold.Edit
    @State private var pin = ""
    @State private var submitting = false
    @State private var failed = false

    var body: some View {
        Section {
            MacPINField("Profile PIN", pin: $pin)
                .disabled(submitting)
            Button { submitting = true } label: { Text(ProfileLockCopy.unlockToEdit) }
                .disabled(submitting || !ProfileLock.isValidPIN(pin))
                .task(id: submitting) {
                    guard submitting else { return }
                    defer { submitting = false; pin = "" }
                    do {
                        edit = try await edit.unlocked(in: session, pin: pin)
                        failed = false
                    } catch { if !Task.isCancelled { failed = true } }
                }
            if failed { Text("Couldn’t unlock this profile.") }
        }
    }
}

private struct MacProfileDraft<HouseholdActions: View>: View {
    let session: MacSession
    let accounts: [Account]
    let householdActions: HouseholdActions
    @Environment(\.dismiss) private var dismiss
    @State private var edit: MacHousehold.Edit
    @State private var name: String
    @State private var avatar: MacAvatarChoice?
    @State private var selected: Set<String>
    @State private var kids: Bool
    @State private var access: HomeLibraryVisibilityModel?
    @State private var libraryChanges: [String: Bool] = [:]
    @State private var failure: LocalizedStringResource?
    @State private var confirmDelete = false

    init(session: MacSession, edit: MacHousehold.Edit, accounts: [Account],
         @ViewBuilder householdActions: () -> HouseholdActions) {
        self.session = session
        self.accounts = accounts
        self.householdActions = householdActions()
        _edit = State(initialValue: edit)
        _name = State(initialValue: edit.profile.name)
        _selected = State(initialValue: Set(edit.membership ?? []))
        _kids = State(initialValue: edit.profile.isKids)
    }

    var body: some View {
        List {
            if edit.needsPIN {
                MacProfileUnlock(session: session, edit: $edit)
            } else {
                draft
            }
            householdActions
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 38)
        .disabled(session.player != nil || session.busy)
        .lineLimit(nil)
        .textFieldStyle(.roundedBorder)
        .toggleStyle(MacSettingsSwitchStyle())
        .task(id: edit.canEditAccess) {
            if edit.canEditAccess { access = session.libraryAccess(for: edit.profile) }
        }
        // A shortcut on a lazy list row only exists while that row is mounted.
        HStack(spacing: 12) {
            if let failure { Text(failure) }
            Spacer()
            Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if !edit.needsPIN {
                Button("Save", action: save)
                    .keyboardShortcut("s")
                    .disabled(session.player != nil || session.busy ||
                              name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                              (name == edit.profile.name && avatar == nil && selected == Set(edit.membership ?? []) &&
                               kids == edit.profile.isKids && libraryChanges.isEmpty))
            }
        }
        .macPageControl()
    }

    private func save() {
        do {
            let changes = libraryChanges.filter { key, _ in selected.contains { key.hasPrefix("\($0):") } }
            try edit.save(in: session, name: name, avatar: avatar, selected: selected, kids: kids,
                          libraryChanges: changes)
            dismiss()
        } catch { failure = "Couldn’t save this profile." }
    }

    @ViewBuilder private var draft: some View {
        MacManagedAvatar(profile: edit.profile, name: $name, choice: $avatar, photo: session.portraits[edit.profile])
            .listRowSeparator(.hidden)
        if edit.canEditAccess {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: $kids) { Text(KidsProfileCopy.title) }
                    .disabled(!kids && !edit.hasOtherManager)
                MacProfileExplanation(text: KidsProfileCopy.explanation)
            }
            .padding(.vertical, 10)
            .profileAccessRow()
            if !accounts.isEmpty {
                Section("Servers") {
                    let mapped = accounts.filter { selected.contains($0.id) && edit.isMapped($0) }
                    let visible = mapped + accounts.filter { !edit.isMapped($0) }
                    ForEach(visible) { account in
                        Group {
                            if edit.isMapped(account) {
                                LabeledContent {
                                    Text(verbatim: edit.profile.homeUserBinding(forPlexAccount: account.id)?.name ?? edit.profile.name)
                                } label: { Label(edit.profile.sourceDisplayName(for: account), systemImage: "lock") }
                            } else {
                                MacProfileAccount(account: account, profile: edit.profile, selected: $selected)
                            }
                        }
                        .profileAccessRow(first: account.id == visible.first?.id, last: account.id == visible.last?.id)
                    }
                }
            }
            if let access {
                MacProfileLibraries(session: session, edit: edit, selected: selected, changes: $libraryChanges, access: access)
            }
        }
        if edit.canDelete {
            Section {
                Button("Delete Profile", role: .destructive) { confirmDelete = true }
                    .alert("Delete this profile?", isPresented: $confirmDelete) {
                        Button("Delete Profile", role: .destructive) {
                            do { try edit.delete(in: session); dismiss() }
                            catch { failure = "Couldn’t delete this profile." }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes \(edit.profile.name) from the household. Signed-in accounts stay connected.")
                    }
            }
        }
    }
}

private struct MacManagedAvatar: View {
    let profile: Profile
    let photo: NSImage?
    @Binding var name: String
    @Binding var choice: MacAvatarChoice?
    @State private var emoji: Bool
    @State private var editing = false
    @State private var hovering = false
    @FocusState private var focused: Bool
    @Environment(\.macReduceTransparency) private var opaque

    init(profile: Profile, name: Binding<String>, choice: Binding<MacAvatarChoice?>, photo: NSImage?) {
        self.profile = profile
        self.photo = photo
        _name = name
        _choice = choice
        _emoji = State(initialValue: profile.avatarEmoji != nil)
    }

    private var preview: Profile {
        var copy = profile
        choice?.apply(to: &copy)
        return copy
    }

    var body: some View {
        let avatar = preview
        VStack(spacing: 8) {
            Button { editing.toggle() } label: {
                MacProfileAvatar(profile: avatar, size: 100, photo: choice == nil ? photo : nil)
                    .overlay(alignment: .bottom) {
                        if hovering || focused || editing {
                            Text(editing ? "Done" : "Edit")
                                .font(.headline).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.75)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(.black.opacity(opaque ? 1 : 0.6))
                        }
                    }
                    .clipShape(.circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .focused($focused)
            .onHover { hovering = $0 }
            .accessibilityLabel(editing ? "Done" : "Picture")
            .help(editing ? "Done" : "Picture")
            TextField("Name", text: $name)
                .labelsHidden().textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(.title2.bold())
                .accessibilityIdentifier("profile-name")
            if editing {
                Picker("Picture", selection: $emoji) {
                    Text(ProfileAvatarCopy.symbols).tag(false)
                    Text(ProfileAvatarCopy.emoji).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                VStack(alignment: .leading, spacing: 8) {
                    MacAvatarGrid(profile: avatar, emoji: emoji, selection: $choice)
                        .id(emoji)
                }
                .frame(height: 128)
                if avatar.avatarImageURL == nil && avatar.avatarPhotoSource == nil {
                    MacAvatarBackground(profile: avatar, accounts: [], selection: $choice)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
    }
}

private struct MacProfileLibraries: View {
    let session: MacSession
    let edit: MacHousehold.Edit
    let selected: Set<String>
    @Binding var changes: [String: Bool]
    let access: HomeLibraryVisibilityModel

    var body: some View {
        let sources = session.accounts.filter { selected.contains($0.id) && edit.canEditLibraries(of: $0) }
        ForEach(sources) { account in
            if let owner = session.library?.source(account.id), !owner.libraries.isEmpty {
                let libraries = owner.sourceChoices
                Section {
                    ForEach(libraries) { entry in
                        Toggle(isOn: Binding(get: { changes[entry.key] ?? access.isVisibleOnHome(entry) },
                                             set: { changes[entry.key] = $0 })) {
                            entry.library.displayName
                        }
                        .profileAccessRow(first: entry.key == libraries.first?.key, last: entry.key == libraries.last?.key)
                    }
                } header: { Text(verbatim: edit.profile.sourceDisplayName(for: account)) }
            }
        }
    }
}

private struct MacPlexProfilePicker: View {
    let account: Account
    let session: MacSession
    let household: MacHousehold
    let select: (PlexHomeUser) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var users: [PlexHomeUser]?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 12) {
            Text("Plex Home").font(.title2.bold())
                .padding(.horizontal, MacPageLayout.headerHeight)
                .frame(minHeight: MacPageLayout.headerHeight)
            if failed {
                Text("Couldn’t load profiles.")
                Button("Retry") { retry += 1 }.macPageControl()
            } else if let users {
                if users.isEmpty { Text("No other profiles.") }
                else {
                    MacPlexUserChoices(account: account, users: users) { user in
                        do { try select(user) } catch { failed = true }
                    }
                }
            } else { ProgressView() }
        }
        .padding(20).frame(width: 416)
        .overlay(alignment: .topLeading) {
            MacSheetNavigationButton(back: true) { dismiss() }.padding(16)
        }
        .macSheetSurface()
        .task(id: retry) {
            failed = false
            users = nil
            guard let store = session.store, household.managesHousehold else { failed = true; return }
            do {
                try household.validate(in: session)
                let roster = try await session.plexHome.users(for: account, store: store)
                try Task.checkCancellation()
                try household.validate(in: session)
                users = roster
                    .filter { !$0.isAdmin && $0.pinRequirementVerified == true }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
#endif
