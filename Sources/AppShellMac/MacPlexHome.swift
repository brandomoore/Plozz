#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureAuthCore
import ProviderPlex
import SharedRendering
import SwiftUI

struct MacPlexGrant {
    let source: Account
    let user: PlexHomeUser
    let discoverToken: String
    let serverToken: String?
    let revision = CredentialRevision()

    var viewerAccount: Account {
        var account = source.withoutCachedPhotos
        account.userID = user.id
        account.userName = user.name
        account.avatarURL = user.avatarURL
        account.credentialRevision = revision
        return account
    }

    // A confirmed empty Plex share allows the viewer's cloud identity but grants no server
    // access for downloads.
    var session: UserSession { viewerAccount.session(token: serverToken ?? discoverToken) }
}

@MainActor @Observable
final class MacPlexHome {
    final class Switch: Identifiable {
        let selection: MacSession.Selection
        let members: [Account]
        var grants: [String: MacPlexGrant] = [:]
        var choices: [PlexHomeUser] = []
        var pinUser: PlexHomeUser?
        var rejectedAccount: Account?
        var selections: [String: String] = [:]
        init(selection: MacSession.Selection, members: [Account]) {
            self.selection = selection
            self.members = members
        }
    }

    var pending: Switch?
    @ObservationIgnored var client: (String) -> PlexAuthClient = {
        PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: $0))
    }
    @ObservationIgnored var linkService: (String) -> PlexAuthService = { PlexAuthService(deviceID: $0) }

    func users(for account: Account, store: AccountStore) async throws -> [PlexHomeUser] {
        guard account.server.provider == .plex, store.loadAccounts().contains(account) else { throw AppError.accessRestricted }
        try OfflineMode.shared.requireNetworkAccess()
        guard let token = store.plexAccountToken(for: account.id), !token.isEmpty else { throw AppError.unauthorized }
        let users = try await client(store.deviceID()).homeUsers(authToken: token)
        try Task.checkCancellation()
        guard store.loadAccounts().contains(account), store.plexAccountToken(for: account.id) == token,
              Set(users.map(\.id)).count == users.count else { throw AppError.accessRestricted }
        return users
    }

    func advance(_ request: Switch, store: AccountStore, challenge: Account? = nil,
                 pin: String? = nil) async throws -> Account? {
        request.rejectedAccount = nil
        for account in request.members where request.grants[account.id] == nil {
            let profile = request.selection.target
            let binding = profile.homeUserBinding(forPlexAccount: account.id)
            let origin = profile.plexHomeImportIdentity
            let imported = origin?.ownerUserID == account.userID ? origin?.homeUserID : nil
            guard account.server.provider == .plex,
                  binding != nil || imported != nil || profile.pendingIdentityAccountIDs.contains(account.id) else { continue }
            func check() throws {
                try Task.checkCancellation()
                guard pending === request, store.loadAccounts().contains(account) else { throw CancellationError() }
            }
            try check()
            let roster: [PlexHomeUser]
            do {
                roster = try await users(for: account, store: store)
            } catch AppError.unauthorized {
                try check()
                request.rejectedAccount = account
                PlozzLog.auth.error("Mac Plex Home roster requires account sign-in")
                throw AppError.unauthorized
            }
            try check()
            guard let userID = binding?.homeUserID ?? imported ?? request.selections[account.id] else {
                request.choices = roster.filter { $0.pinRequirementVerified == true && (!profile.isKids || $0.isRestricted) }
                guard !request.choices.isEmpty else { throw AppError.accessRestricted }
                return account
            }
            guard let user = roster.first(where: { $0.id == userID }), user.pinRequirementVerified == true,
                  !profile.isKids || binding != nil || imported != nil || user.isRestricted,
                  let ownerToken = store.plexAccountToken(for: account.id) else { throw AppError.accessRestricted }
            let response = challenge == account && user.requiresPIN ? pin : nil
            if user.requiresPIN && response == nil {
                request.pinUser = user
                return account
            }
            let auth = client(store.deviceID())
            let token = try await auth.switchHomeUser(uuid: user.id, pin: response, authToken: ownerToken)
            try check()
            request.pinUser = nil
            let serverToken = try await auth.serverAccessToken(forServerID: account.server.id, authToken: token)
            try check()
            guard store.plexAccountToken(for: account.id) == ownerToken else { throw AppError.accessRestricted }
            request.grants[account.id] = .init(source: account, user: user, discoverToken: token, serverToken: serverToken)
        }
        return nil
    }
}

struct MacPlexUserChoices: View {
    let account: Account
    let users: [PlexHomeUser]
    var scrolls = true
    let select: (PlexHomeUser) -> Void
    @Environment(\.themePalette) private var palette
    private static let rowHeight: CGFloat = 40

    var body: some View {
        Group {
            if scrolls {
                ScrollView { rows }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(CGFloat(users.count), 9.5) * Self.rowHeight + 8)
            } else {
                rows
            }
        }
        .background(palette.fill.opacity(0.55), in: CardGeometry.card)
        .clipShape(CardGeometry.card)
        .overlay { CardGeometry.card.strokeBorder(palette.cardBorder, lineWidth: 0.5).allowsHitTesting(false) }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(users) { user in
                Button { select(user) } label: {
                    HStack(spacing: 10) {
                        MacServerPortrait(name: user.name, url: account.homePhotoURL(userID: user.id, fallback: user.avatarURL),
                                          source: .init(accountID: account.id, homeUserID: user.id), size: 28)
                        Text(verbatim: user.name).font(.body.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        if user.requiresPIN { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary) }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: Self.rowHeight)
                }
                .buttonStyle(RowStyle())
                .accessibilityLabel(Text(verbatim: user.name))
                .accessibilityValue(Text("Locked"), isEnabled: user.requiresPIN)
            }
        }
        .padding(4)
    }

    private struct RowStyle: ButtonStyle {
        @State private var hovered = false

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: CardGeometry.radius - 4, style: .continuous)
            configuration.label
                .background(.primary.opacity(configuration.isPressed ? 0.14 : hovered ? 0.08 : 0), in: shape)
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .onHover { hovered = $0 }
        }
    }
}

struct MacPlexUnlock: View {
    let session: MacSession
    let request: MacPlexHome.Switch
    var chooser: MacChooserPrompt?
    @State private var challenge: Account?
    @State private var pin = ""
    @State private var running = true
    @State private var failure: LocalizedStringResource?
    @State private var signIn: PlexAuthViewModel?

    var body: some View {
        if let chooser, let signIn {
            MacSetupScroll(size: chooser.size) { link(signIn) }
        } else if let signIn {
            link(signIn)
        } else if let chooser {
            chooser.page(unlock, back: selectedAccount != nil, cancel: cancel)
        } else {
            unlock.overlay(alignment: .topLeading) {
                MacSheetNavigationButton(back: selectedAccount != nil, action: cancel).padding(16)
            }.macSheetSurface()
        }
    }

    private func link(_ signIn: PlexAuthViewModel) -> some View {
        MacPlexLink(plex: signIn)
            .environment(\.macSignInBack, {
                signIn.cancel()
                self.signIn = nil
            })
            .interactiveDismissDisabled()
            .onDisappear { signIn.cancel() }
    }

    private var selectedAccount: Account? {
        guard !running, let challenge, request.selections[challenge.id] != nil else { return nil }
        return challenge
    }

    private func cancel() {
        guard session.plexHome.pending === request else { return }
        if let selectedAccount {
            pin = ""
            request.selections[selectedAccount.id] = nil
            request.pinUser = nil
            running = true
        } else {
            session.cancelPlexSwitch()
        }
    }

    private var unlock: some View {
        VStack(spacing: 16) {
            let profile = request.selection.target
            if let chooser, request.choices.isEmpty,
               challenge.map({ request.selections[$0.id] == nil }) ?? true {
                chooser.identity.accessibilityAddTraits(.isHeader)
                if let user = request.pinUser, user.name != profile.name {
                    Text(verbatim: user.name).font(.headline)
                }
            } else if request.choices.isEmpty {
                if let user = request.pinUser, let challenge {
                    MacServerPortrait(name: user.name, url: challenge.homePhotoURL(userID: user.id, fallback: user.avatarURL),
                                      source: .init(accountID: challenge.id, homeUserID: user.id), size: 80)
                } else {
                    MacProfileAvatar(profile: profile, size: 80, photo: session.portraits[profile])
                }
                Text(verbatim: request.pinUser?.name ?? profile.name).font(.title2.bold())
            } else {
                Text("Which Plex user are you?").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 36)
            }
            if running {
                ProgressView()
                    .frame(height: chooser == nil ? nil : MacPINField.slotHeight)
            } else if let challenge {
                if request.choices.isEmpty {
                    MacPINField("Plex PIN", pin: $pin) { running = true }
                        .labelsHidden()
                        .accessibilityHint(Text(verbatim: challenge.server.name))
                        .disabled(session.offlineMode || request.rejectedAccount != nil)
                } else {
                    Text(verbatim: challenge.server.name).foregroundStyle(.secondary)
                    MacPlexUserChoices(account: challenge, users: request.choices, scrolls: chooser == nil) { user in
                        request.selections[challenge.id] = user.id
                        request.choices = []
                        running = true
                    }
                }
            }
            if let failure { Text(failure).fixedSize(horizontal: false, vertical: true) }
            if !running && request.choices.isEmpty {
                if session.offlineMode {
                    Button("Go Online") {
                        session.setOfflineMode(false)
                        running = true
                    }.macProviderPrimary()
                } else if let account = request.rejectedAccount, let store = session.store {
                    Text(verbatim: account.server.name).foregroundStyle(.secondary).lineLimit(2)
                    ViewThatFits(in: .horizontal) {
                        HStack { recoveryActions(account, store: store) }.fixedSize()
                        VStack { recoveryActions(account, store: store) }
                    }
                } else if challenge == nil {
                    Button("Retry") { running = true }
                        .keyboardShortcut(.defaultAction)
                        .macPageControl()
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(24).frame(width: 416)
        .interactiveDismissDisabled()
        .task(id: running) {
            guard running else { return }
            failure = nil
            defer { running = false; pin = "" }
            do { challenge = try await session.advancePlexSwitch(request, challenge: challenge, pin: pin) }
            catch {
                guard !Task.isCancelled, session.plexHome.pending === request else { return }
                if request.pinUser == nil || request.rejectedAccount != nil {
                    challenge = nil
                    request.pinUser = nil
                }
                if request.rejectedAccount != nil {
                    failure = "This saved sign-in is unavailable. Sign in again."
                } else if error as? AppError == .unauthorized, challenge != nil, !pin.isEmpty {
                    failure = ProfileLockCopy.incorrectPIN
                } else if error is OfflineModeError {
                    failure = "Unavailable in Offline Mode."
                } else if error as? AppError == .serverUnreachable {
                    failure = "Couldn't connect to the server. Check your connection and try again."
                } else if let error = error as? AppError, error != .accessRestricted, error != .unauthorized {
                    failure = error.userMessage
                } else {
                    failure = ProfileLockCopy.plexSwitchFailed
                }
            }
        }
    }

    @ViewBuilder private func recoveryActions(_ account: Account, store: AccountStore) -> some View {
        Button("Retry") { running = true }.macPageControl()
        Button("Sign In Again") { [session, request] in
            let service = session.plexHome.linkService(store.deviceID())
            let model = PlexAuthViewModel(service: service, reconnectingAccount: account) { [weak session, weak request] login in
                guard let session, let request else { throw CancellationError() }
                try session.reconnectPlex(login, account: account, request: request)
            }
            signIn = model
            model.start()
        }.macProviderPrimary()
    }
}
#endif
