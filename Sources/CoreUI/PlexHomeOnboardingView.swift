#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import SwiftUI
#if os(iOS)
import UIKit
#endif

public enum PlexHomeProfileImportResult: Equatable, Sendable {
    case added, existing, chooseViewer, failed
}

/// One Plex Home decision followed by the viewer's identity, without authenticating
/// any of the other profiles being imported.
public struct PlexHomeOnboardingView: View {
    private let users: [PlexHomeUser]
    private let serverName: String
    private let existingUserIDs: Set<String>
    private let profileChoices: [String: [String: String]]
    private let onSelect: (PlexHomeUser, Bool, [String: String]) -> Bool
    private let onImportAll: ([String: String]) -> PlexHomeProfileImportResult
    private let onSetupBack: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        serverName: String, users: [PlexHomeUser], existingUserIDs: Set<String>,
        profileChoices: [String: [String: String]], onSetupBack: (() -> Void)? = nil,
        onImportAll: @escaping ([String: String]) -> PlexHomeProfileImportResult,
        onSelect: @escaping (PlexHomeUser, Bool, [String: String]) -> Bool
    ) {
        self.users = users
        self.serverName = serverName
        self.existingUserIDs = existingUserIDs
        self.profileChoices = profileChoices
        self.onSetupBack = onSetupBack
        self.onImportAll = onImportAll
        self.onSelect = onSelect
    }

    public var body: some View {
        PlexHomeOnboardingContent(
            serverName: serverName, users: users, existingUserIDs: existingUserIDs,
            profileChoices: profileChoices, reduceMotion: reduceMotion,
            onSetupBack: onSetupBack, onImportAll: onImportAll, onSelect: onSelect
        )
    }
}

struct PlexHomeOnboardingContent: View {
    let serverName: String
    let users: [PlexHomeUser]
    let existingUserIDs: Set<String>
    let profileChoices: [String: [String: String]]
    let reduceMotion: Bool
    let onSelect: (PlexHomeUser, Bool, [String: String]) -> Bool
    let onImportAll: ([String: String]) -> PlexHomeProfileImportResult
    let onSetupBack: (() -> Void)?
    private enum Stage: Hashable { case choice, added, existing, allProfiles, pendingAllProfiles, oneUser }
    @State private var stage: Stage = .choice
    private enum Action { case importAll, select(PlexHomeUser, Bool) }
    @State private var pendingAction: Action?
    @State private var selectedProfiles: [String: String] = [:]
    @State private var importFailed = false
    @State private var expandsExisting = false
    @State private var expandsNew = false
    @FocusState private var focused: String?

    init(
        serverName: String, users: [PlexHomeUser], existingUserIDs: Set<String>,
        profileChoices: [String: [String: String]], reduceMotion: Bool,
        onSetupBack: (() -> Void)? = nil,
        onImportAll: @escaping ([String: String]) -> PlexHomeProfileImportResult,
        onSelect: @escaping (PlexHomeUser, Bool, [String: String]) -> Bool
    ) {
        self.serverName = serverName
        self.users = users
        self.existingUserIDs = existingUserIDs
        self.profileChoices = profileChoices
        _stage = State(initialValue: users.count == 1 ? .oneUser : .choice)
        self.reduceMotion = reduceMotion
        self.onSetupBack = onSetupBack
        self.onImportAll = onImportAll
        self.onSelect = onSelect
    }

    private var orderedUsers: [PlexHomeUser] {
        users.sorted {
            if $0.isAdmin != $1.isAdmin { return $0.isAdmin }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 16)),
            removal: .opacity.combined(with: .offset(y: -12))
        )
    }

    var body: some View {
        ScrollView {
            ZStack(alignment: .top) {
                if let action = pendingAction, let user = unresolvedUser(for: action) {
                    localProfileSelection(for: user, action: action)
                } else {
                    switch stage {
                    case .allProfiles, .pendingAllProfiles, .oneUser:
                        userSelection(addAllProfiles: stage != .oneUser)
                            .transition(pageTransition)
                    case .added, .existing:
                        importConfirmation
                            .transition(pageTransition)
                    case .choice:
                        importChoice
                            .transition(pageTransition)
                    }
                }
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
        .defaultScrollAnchor(.top)
        .defaultScrollAnchor(.center, for: .alignment)
        #if os(iOS)
        .toolbar {
            if let onSetupBack {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back", systemImage: "chevron.backward") {
                        if pendingAction != nil {
                            cancelProfileChoice()
                        } else if (stage == .oneUser || stage == .pendingAllProfiles) && users.count > 1 {
                            returnToImportChoice()
                        } else { onSetupBack() }
                    }
                }
            }
        }
        #endif
        .animation(
            reduceMotion ? .easeInOut(duration: 0.14) : .smooth(duration: 0.38, extraBounce: 0),
            value: stage
        )
        .task(id: stage) {
            if stage == .added || stage == .existing {
                do {
                    try await Task.sleep(for: .milliseconds(reduceMotion ? 800 : 1_000))
                    guard !Task.isCancelled else { return }
                    stage = .allProfiles
                } catch is CancellationError {
                    return
                } catch {
                    PlozzLog.app.error("Plex Home confirmation transition failed: \(error)")
                    stage = .allProfiles
                }
            } else {
                focused = stage == .choice ? "add-all" : orderedUsers.first?.id
            }
        }
    }

    private var importChoice: some View {
        VStack(spacing: 28) {
            profileGroups
            OnboardingHeader(Text("Who should use \(serverName)?"))
            VStack(spacing: 16) {
                Button { perform(.importAll) } label: {
                    if users.count == 2 { Text("Connect both profiles") }
                    else { Text("Connect all \(users.count) profiles") }
                }
                .plozzActionButton(role: .primary)
                .focused($focused, equals: "add-all")
                .accessibilityIdentifier("plex-home-add-all")
                Button("Choose one profile") { importFailed = false; stage = .oneUser }
                    .plozzActionButton(role: .secondary)
                    .accessibilityIdentifier("plex-home-just-me")
            }
            if importFailed { connectionError }
        }
    }

    private var importConfirmation: some View {
        VStack(spacing: 28) {
            Label {
                if stage == .added { Text("Profiles added") }
                else { Text("Profiles ready") }
            } icon: {
                Image(systemName: "checkmark.circle.fill")
            }
            .font(.title2.weight(.bold))
            .accessibilityAddTraits(.isHeader)
        }
    }

    private var connectionError: some View {
        Text("Couldn’t connect the selected profiles. Try again.")
            .plozzForeground(.secondary)
    }

    @ViewBuilder private var profileGroups: some View {
        let existing = orderedUsers.filter { existingUserIDs.contains($0.id) }
        let new = orderedUsers.filter { !existingUserIDs.contains($0.id) }
        if !existing.isEmpty && !new.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    avatarGroup(deviceHeading, existing, expanded: $expandsExisting)
                    Divider()
                    avatarGroup(Text("New profiles from Plex"), new, expanded: $expandsNew)
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 20) {
                    avatarGroup(deviceHeading, existing, expanded: $expandsExisting)
                    Divider()
                    avatarGroup(Text("New profiles from Plex"), new, expanded: $expandsNew)
                }
            }
        } else if new.isEmpty {
            avatarGroup(deviceHeading, existing, expanded: $expandsExisting)
        } else {
            avatarGroup(Text("New profiles from Plex"), new, expanded: $expandsNew)
        }
    }

    private var deviceHeading: Text {
        #if os(tvOS)
        Text("Already on this Apple TV")
        #elseif os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .pad: Text("Already on this iPad")
        case .phone: Text("Already on this iPhone")
        default: Text("Already on this device")
        }
        #else
        Text("Already on this device")
        #endif
    }

    private func avatarGroup(_ title: Text, _ members: [PlexHomeUser], expanded: Binding<Bool>) -> some View {
        VStack(spacing: 12) {
            title.font(.headline).accessibilityAddTraits(.isHeader)
            WrappingHStackLayout(alignment: .center, spacing: 10, lineSpacing: 12) {
                ForEach(expanded.wrappedValue || members.count <= 6 ? members : Array(members.prefix(5))) { user in
                    VStack(spacing: 6) {
                        PlexHomeUserAvatar(user: user, size: previewAvatarSize)
                        Text(verbatim: user.name).font(.caption).lineLimit(2)
                    }
                    .frame(width: previewAvatarSize + 36)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: user.name))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("plex-home-preview-\(user.id)")
                }
                if members.count > 6 {
                    Button {
                        expanded.wrappedValue.toggle()
                    } label: {
                        if expanded.wrappedValue { Text("Show fewer") }
                        else { Text("Show \(members.count - 5) more") }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private var previewAvatarSize: CGFloat {
        #if os(tvOS)
        64
        #else
        52
        #endif
    }

    private func userSelection(addAllProfiles: Bool) -> some View {
        VStack(spacing: 24) {
            OnboardingHeader(addAllProfiles ? Text("Choose your profile") : Text("Choose your Plex user"))
            VStack(spacing: 14) {
                ForEach(orderedUsers) { user in
                    Button {
                        perform(.select(user, addAllProfiles))
                    } label: {
                        PlexHomeUserRow(user: user, showsOwnerBadge: user.isAdmin)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    #if os(tvOS)
                    .buttonStyle(SettingsFocusButtonStyle())
                    #else
                    .buttonStyle(.plain)
                    #endif
                    .focused($focused, equals: user.id)
                    .accessibilityIdentifier("plex-home-user-\(user.id)")
                }
            }
            if importFailed { connectionError }
            if stage != .allProfiles && users.count > 1 && showsInlineBack {
                Button("Back", action: returnToImportChoice)
                    .plozzActionButton(role: .secondary)
                    .accessibilityIdentifier("plex-home-back")
            }

        }
        #if os(tvOS)
        .onExitCommand {
            if stage != .allProfiles && users.count > 1 { returnToImportChoice() }
            else { onSetupBack?() }
        }
        #endif
    }

    private func unresolvedUser(for action: Action) -> PlexHomeUser? {
        let targets: [PlexHomeUser]
        switch action {
        case .importAll, .select(_, true): targets = orderedUsers
        case .select(let user, false): targets = [user]
        }
        return targets.first { profileChoices[$0.id] != nil && selectedProfiles[$0.id] == nil }
    }

    private func perform(_ action: Action) {
        importFailed = false
        guard unresolvedUser(for: action) == nil else { pendingAction = action; return }
        pendingAction = nil
        switch action {
        case .importAll:
            switch onImportAll(selectedProfiles) {
            case .added: stage = .added
            case .existing: stage = .existing
            case .chooseViewer: stage = .pendingAllProfiles
            case .failed: importFailed = true; selectedProfiles = [:]
            }
        case .select(let user, let all):
            importFailed = !onSelect(user, all, selectedProfiles)
            if importFailed || !all { selectedProfiles = [:] }
        }
    }

    private func cancelProfileChoice() {
        pendingAction = nil
        selectedProfiles = [:]
    }

    private func returnToImportChoice() {
        cancelProfileChoice()
        importFailed = false
        stage = .choice
    }

    private func localProfileSelection(for user: PlexHomeUser, action: Action) -> some View {
        let choices = (profileChoices[user.id] ?? [:]).sorted {
            let order = $0.value.localizedCaseInsensitiveCompare($1.value)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
        return VStack(spacing: 16) {
            OnboardingHeader(Text("Choose your profile"))
            Text(verbatim: user.name)
            ForEach(choices, id: \.key) { choice in
                Button {
                    selectedProfiles[user.id] = choice.key
                    perform(action)
                } label: { Text(verbatim: choice.value) }
                .plozzActionButton(role: .secondary)
                .focused($focused, equals: choice.key)
                .accessibilityIdentifier("plex-home-local-profile-\(choice.key)")
            }
            if showsInlineBack {
                Button("Back", action: cancelProfileChoice)
                    .plozzActionButton(role: .secondary)
            }
        }
        .task(id: user.id) { focused = choices.first?.key }
        #if os(tvOS)
        .onExitCommand(perform: cancelProfileChoice)
        #endif
    }

    private var showsInlineBack: Bool {
        #if os(iOS)
        onSetupBack == nil
        #else
        true
        #endif
    }
}
#endif
