#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import TraktService
import SimklService
import WetrakrService
import MDBListService
import PublicMetaDBService
import AniListService
import MALService
import LastFmService

struct IntegrationsDetailView: View {
    let trakt: TraktService
    let simkl: SimklService
    let wetrakr: WetrakrService
    var publicMetaDB: PublicMetaDBService? = nil
    var makePublicMetaDBHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeTraktHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeSimklHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeWetrakrHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var mdbListHistory: MDBListHistoryActions? = nil
    var makeAniListHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    var makeMALHistoryImport: (@MainActor () -> TrackerHistoryImportSession)? = nil
    let anilist: AniListService
    let mal: MALService
    let lastfm: LastFmService
    @Bindable var playback: PlaybackSettingsModel
    let serverCount: Int
    @State private var confirmingTraktReconnect = false
    @State private var confirmingWetrakrReconnect = false
    @Environment(\.mdbListService) private var mdbList
    #if os(tvOS)
    @Environment(\.settingsInWorkspace) private var inWorkspace
    @Environment(SettingsSearchRequest.self) private var searchRequest: SettingsSearchRequest?
    #endif

    @ViewBuilder private var trackerPage: some View {
        #if os(tvOS)
        if let searchRequest, let account = SettingsSearchCatalog.entry(id: searchRequest.targetID)?.page.trackerAccount {
            if let row = rows.first(where: { $0.id == account.rowID }) {
                SettingsFormRowPage(row: row, showsBack: false)
            } else {
                ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
            }
        } else {
            SettingsSplitLayout(title: "Trackers", rows: rows)
        }
        #else
        SettingsSplitLayout(title: "Trackers", rows: rows)
        #endif
    }

    var body: some View {
        trackerPage
            .confirmationDialog("Reconnect Trakt for this profile?", isPresented: $confirmingTraktReconnect, titleVisibility: .visible) {
                Button("Reconnect Trakt", role: .destructive) { trakt.connect() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Try Retry first. Reconnecting replaces this profile's Trakt connection on all your Plozz devices. Other profiles are not affected.")
            }
            .onChange(of: trakt.phase) { _, _ in
                confirmingTraktReconnect = false
            }
            .confirmationDialog("Reconnect WeTrakr for this profile?", isPresented: $confirmingWetrakrReconnect, titleVisibility: .visible) {
                Button("Reconnect WeTrakr", role: .destructive) { wetrakr.connect() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Try Retry first. Reconnecting replaces this profile's WeTrakr connection on all your Plozz devices. Other profiles are not affected.")
            }
            .onChange(of: wetrakr.phase) { _, _ in
                confirmingWetrakrReconnect = false
            }
            .task(id: mdbList != nil) {
                // Load all statuses up front so the left list's value
                // summaries are correct before any row is focused.
                async let t: Void = trakt.refreshStatus()
                async let s: Void = simkl.refreshStatus()
                async let w: Void = wetrakr.refreshStatus()
                async let d: Void? = mdbList?.refreshStatus()
                async let a: Void = anilist.refreshStatus()
                async let m: Void = mal.refreshStatus()
                async let l: Void = lastfm.refreshStatus()
                _ = await (t, s, w, d, a, m, l)
            }
    }

    private var rows: [SettingsSplitRow] {
        @Bindable var playback = playback

        var trackers: [SettingsSplitRow] = [
            SettingsSplitRow(
                id: "trakt",
                verbatimTitle: "Trakt",
                description: SettingsSearchPage.trakt.trackerDescription,
            ) {
                if case let .connecting(userCode, verificationURL, expiresAt) = trakt.phase {
                    DeviceCodeConnectingView(
                        serviceName: "Trakt",
                        userCode: userCode,
                        verificationURL: verificationURL,
                        expiresAt: expiresAt,
                        codeLifetime: trakt.codeLifetime,
                        onCancel: { trakt.cancelConnect() }
                    )
                } else if case let .syncError(message, canReconnect) = trakt.phase {
                    Text(message)
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await trakt.refreshStatus() } }
                    if canReconnect {
                        Button("Reconnect Trakt") { confirmingTraktReconnect = true }
                    }
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(trakt.phase),
                        onConnect: { trakt.connect() },
                        onCancel: { trakt.cancelConnect() },
                        onDisconnect: { Task { await trakt.disconnect() } }
                    ) {
                        TrackerAccountSettingsRows(tracker: trakt, makeSession: makeTraktHistoryImport)
                    }
                }
            },
            SettingsSplitRow(
                id: "simkl",
                verbatimTitle: "Simkl",
                description: SettingsSearchPage.simkl.trackerDescription,
            ) {
                if case let .connecting(userCode, verificationURL, expiresAt) = simkl.phase {
                    DeviceCodeConnectingView(
                        serviceName: "Simkl",
                        userCode: userCode,
                        verificationURL: verificationURL,
                        expiresAt: expiresAt,
                        codeLifetime: simkl.codeLifetime,
                        onCancel: { simkl.cancelConnect() }
                    )
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(simkl.phase),
                        onConnect: { simkl.connect() },
                        onCancel: { simkl.cancelConnect() },
                        onDisconnect: { Task { await simkl.disconnect() } }
                    ) {
                        TrackerAccountSettingsRows(tracker: simkl, makeSession: makeSimklHistoryImport)
                    }
                }
            },
            SettingsSplitRow(
                id: "wetrakr",
                verbatimTitle: "WeTrakr",
                description: SettingsSearchPage.wetrakr.trackerDescription
            ) {
                if case let .connecting(userCode, verificationURL, expiresAt) = wetrakr.phase {
                    DeviceCodeConnectingView(
                        serviceName: "WeTrakr", userCode: userCode,
                        verificationURL: verificationURL, expiresAt: expiresAt,
                        codeLifetime: wetrakr.codeLifetime, onCancel: { wetrakr.cancelConnect() }
                    )
                } else if case let .syncError(message, canReconnect) = wetrakr.phase {
                    Text(message).foregroundStyle(.secondary)
                    Button("Retry") { Task { await wetrakr.refreshStatus() } }
                    if canReconnect {
                        Button("Reconnect WeTrakr") { confirmingWetrakrReconnect = true }
                    }
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(wetrakr.phase), onConnect: { wetrakr.connect() },
                        onCancel: { wetrakr.cancelConnect() },
                        onDisconnect: { Task { await wetrakr.disconnect() } }
                    ) {
                        TrackerAccountSettingsRows(tracker: wetrakr, makeSession: makeWetrakrHistoryImport)
                    }
                }
            },
            SettingsSplitRow(
                id: "anilist",
                verbatimTitle: "AniList",
                description: SettingsSearchPage.anilist.trackerDescription,
            ) {
                if case .awaitingToken = anilist.phase {
                    AniListTokenEntryView(anilist: anilist)
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(anilist.phase),
                        onConnect: { anilist.connect() },
                        onCancel: { anilist.cancelConnect() },
                        onDisconnect: { Task { await anilist.disconnect() } }
                    ) {
                        TrackerAccountSettingsRows(tracker: anilist, makeSession: makeAniListHistoryImport)
                    }
                }
            },
            SettingsSplitRow(
                id: "mal",
                verbatimTitle: "MyAnimeList",
                description: SettingsSearchPage.myanimelist.trackerDescription,
            ) {
                if case .awaitingAuthorizationCode = mal.phase {
                    MALAuthorizationCodeEntryView(mal: mal)
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(mal.phase),
                        onConnect: { mal.connect() },
                        onCancel: { mal.cancelConnect() },
                        onDisconnect: { Task { await mal.disconnect() } }
                    ) {
                        TrackerAccountSettingsRows(tracker: mal, makeSession: makeMALHistoryImport)
                    }
                }
            },
            SettingsSplitRow(
                id: "lastfm",
                verbatimTitle: "Last.fm",
                description: TrackerRowPhase(lastfm.phase) == .connecting ? nil : SettingsSearchPage.lastfm.trackerDescription,
            ) {
                if case let .connecting(authURL, _) = lastfm.phase {
                    LastFmConnectingView(
                        authURL: authURL,
                        onCancel: { lastfm.cancelConnect() }
                    )
                } else {
                    trackerActionBar(
                        phase: TrackerRowPhase(lastfm.phase),
                        onConnect: { lastfm.connect() },
                        onCancel: { lastfm.cancelConnect() },
                        onDisconnect: { Task { await lastfm.disconnect() } }
                    ) {
                        TrackerActivationRow(tracker: lastfm, trackerID: "lastfm")
                    }
                }
            }
        ]

        let watchStatus: [SettingsSplitRow] = [
            SettingsSplitRow(
                id: "sync-across-servers",
                title: "Watch status"
            ) {
                TrackerOnlyWatchHistoryControl(playback: playback)
                if !playback.settings.trackerOnlyWatchHistory {
                    SettingsDescribedControl {
                        Toggle("Sync across servers", isOn: $playback.settings.syncWatchAcrossServers)
                            .disabled(!canSyncAcrossServers)
                            .settingsSearchAnchor("cross-server-watch-sync")
                    } description: {
                        Text("Sync watched status and playback progress across all your servers. Mark a movie watched in Plozz, and it’s marked watched on every server that has it.")
                    }
                }
            }
        ]

        #if os(tvOS)
        if inWorkspace {
            let phases: [TrackerRowPhase] = [
                .init(trakt.phase), .init(simkl.phase), .init(wetrakr.phase),
                .init(anilist.phase), .init(mal.phase), .init(lastfm.phase)
            ]
            trackers = zip(trackers, phases).map { row, phase in
                let page = row.page(summary: phase.summary)
                if case .connected = phase { return page.groupedContent() }
                return page
            }
        }
        #endif
        if let mdbList {
            var row = SettingsSplitRow(id: "mdblist", verbatimTitle: "MDBList") {
                MDBListSettingsContent(service: mdbList, history: mdbListHistory)
            }
            #if os(tvOS)
            if inWorkspace {
                row = row.page(summary: TrackerRowPhase(mdbList.phase).summary).groupedContent()
            }
            #endif
            trackers.append(row)
        }
        if let publicMetaDB {
            var row = SettingsSplitRow(
                id: "publicmetadb",
                verbatimTitle: "PublicMetaDB"
            ) {
                PublicMetaDBSettingsContent(service: publicMetaDB, makeHistoryImport: makePublicMetaDBHistoryImport)
            }
            #if os(tvOS)
            if inWorkspace {
                row = row.page(summary: PublicMetaDBConnectionStatus(phase: publicMetaDB.phase).text).groupedContent()
            }
            #endif
            trackers.append(row)
        }
        let pages = SettingsSearchPage.trackerPages(weTrakr: wetrakr.isConfigured, music: true,
                                                    publicMetaDB: publicMetaDB != nil, mdbList: mdbList != nil)
        return pages.compactMap { page -> SettingsSplitRow? in
            guard var row = trackers.first(where: { $0.id == page.trackerAccount?.rowID }) else { return nil }
            row.leadingIcon = AnyView(TrackerMark(page: page, size: 44))
            return row
        } + watchStatus
    }

    /// The status + action controls shown in a tracker's detail pane for every
    /// phase except the active connecting flow (which renders its own QR / code
    /// entry with its own Cancel). Reuses the same phase vocabulary as the old
    /// `TrackerRow` so behaviour is unchanged — just relocated to the detail pane.
    @ViewBuilder
    private func trackerActionBar<Settings: View>(
        phase: TrackerRowPhase,
        onConnect: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onDisconnect: @escaping () -> Void,
        @ViewBuilder settings: () -> Settings
    ) -> some View {
        switch phase {
        case .loading:
            HStack(spacing: 12) {
                ProgressView().controlSize(.small)
                Text("Checking status…")
                    .font(.callout)
                    .plozzForeground(.secondary)
            }
        case .unavailable:
            Text("This tracker isn't configured in this build.")
                .font(.callout)
                .plozzForeground(.secondary)
        case .disconnected:
            Button(action: onConnect) {
                Label("Connect", systemImage: "link")
            }
        case .connecting:
            Button(role: .cancel, action: onCancel) {
                Text("Cancel")
            }
        case let .connected(username):
            settings()
            SettingsSectionGroup("Account") {
                TrackerConnectedStatus(username: username)
                Button(role: .destructive, action: onDisconnect) {
                    Label("Disconnect", systemImage: "xmark.circle")
                }
            }
        case .error(let message):
            VStack(alignment: .leading, spacing: 18) {
                Label("Couldn't connect", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                // The reason, which the phase has been carrying all along and this
                // view was discarding. "Couldn't connect" alone sends someone to
                // check their Wi-Fi when the service has actually rejected the
                // app's credentials — a wrong diagnosis is worse than a vague one,
                // because Retry cannot fix it and nothing says so.
                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button(action: onConnect) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            }
        }
    }

    // MARK: - Row phase mapping

    private var canSyncAcrossServers: Bool { serverCount >= 2 }
}

// MARK: - AniList Relay Code Entry (expanded panel)

struct AniListTokenEntryView: View {
    let anilist: AniListService
    @State private var codeInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Scan the QR code or visit the URL on your phone, sign in to AniList, then enter the code shown:")
                .font(.callout)
                .plozzForeground(.secondary)

            if case let .awaitingToken(authorizationURL) = anilist.phase {
                HStack(alignment: .center, spacing: 32) {
                    QRCodeView(authorizationURL)
                        .frame(width: 160, height: 160)
                        .padding(10)
                        .background(.white, in: RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control))

                    VStack(alignment: .leading, spacing: 12) {
                        Text("plozz.app/anilist")
                            .font(.title3.weight(.semibold))
                        TextField("Enter code", text: $codeInput)
                        HStack(spacing: 16) {
                            Button("Connect") {
                                Task { await anilist.submitToken(codeInput) }
                            }
                            .disabled(codeInput.trimmingCharacters(in: .whitespaces).count < 4)
                            Button("Cancel", role: .cancel) {
                                anilist.cancelConnect()
                            }
                        }
                    }
                }
            }
        }
    }
}

struct MALAuthorizationCodeEntryView: View {
    let mal: MALService
    @State private var codeInput: String = ""

    var body: some View {
        if case let .awaitingAuthorizationCode(authorizationURL) = mal.phase {
            TrackerPhoneEntryPanel(
                instruction: "Scan the QR code or visit the URL on your phone, sign in to MyAnimeList, then enter the code shown:",
                qrPayload: authorizationURL, website: "plozz.app/myanimelist"
            ) {
                TextField("Enter code", text: $codeInput)
                HStack(spacing: 16) {
                    Button("Connect") {
                        mal.submitAuthorizationCode(codeInput)
                    }
                    .disabled(codeInput.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)
                    Button("Cancel", role: .cancel) {
                        mal.cancelConnect()
                    }
                }
            }
        }
    }
}

// MARK: - Shared Components

/// Last.fm desktop-auth connecting view. Shows a QR to the Last.fm approval page;
/// the user scans it and approves on their phone (NO code typed on the TV), and
/// the service polls in the background until it flips to Connected.
struct LastFmConnectingView: View {
    let authURL: String
    let onCancel: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 32) {
            QRCodeView(authURL)
                .frame(width: 180, height: 180)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control))

            VStack(alignment: .leading, spacing: 12) {
                Text("Scan with your phone and approve access.")
                    .font(.callout)
                HStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for approval…")
                        .font(.callout)
                        .plozzForeground(.secondary)
                }
                .padding(.top, 4)
                Button(role: .cancel, action: onCancel) {
                    Text("Cancel")
                }
                .padding(.top, 16)
            }

            Spacer(minLength: 0)
        }
    }
}

/// Reusable device-code connecting view (QR + code + countdown) for Trakt/Simkl.
struct DeviceCodeConnectingView: View {
    let serviceName: String
    let userCode: String
    let verificationURL: String
    let expiresAt: Date
    let codeLifetime: TimeInterval
    let onCancel: () -> Void
    var verificationURLComplete: String? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 32) {
            QRCodeView(verificationURLComplete ?? TrackerPairingLink.activationURL(verificationURL: verificationURL, code: userCode))
                .frame(width: 180, height: 180)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control))

            Text("OR")
                .font(.title3.weight(.bold))
                .plozzForeground(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                Text(displayURL)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(userCode)
                    .font(.plozzCode(size: 52))
                    .tracking(8)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: PlozzTheme.Metrics.Radius.control))
                HStack(spacing: 14) {
                    TrackerExpiryCountdown(expiresAt: expiresAt, lifetime: codeLifetime)
                        .frame(width: 64, height: 64)
                    Text("Waiting for approval…")
                        .font(.callout)
                        .plozzForeground(.secondary)
                }
                Button(role: .cancel, action: onCancel) {
                    Text("Cancel")
                }
                .padding(.top, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var displayURL: String {
        var trimmed = verificationURL
        for prefix in ["https://", "http://"] where trimmed.hasPrefix(prefix) {
            trimmed.removeFirst(prefix.count)
        }
        return trimmed
    }
}

/// Open-source credits & licensing.
struct AttributionsDetailView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                SettingsPageHeader(SettingsCopy.attributions)
                Text(PlozzAttributions.introduction)
                    .font(.callout)
                    .plozzForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(PlozzAttributions.entries) { entry in
                    AttributionCard(
                        title: entry.title,
                        text: entry.detail,
                        licenses: entry.licenses
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
    }

}

/// A single focusable credit card with the shared inverted-card focus look
/// and optional license badge pills.
private struct AttributionCard: View {
    let title: String   // l10n:content — third-party project name (legal attribution)
    let text: String
    var licenses: [PlozzAttributionLicense] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.headline.weight(.semibold))
                Spacer()
                ForEach(licenses) { badge in
                    licenseBadge(badge)
                }
            }
            Text(text)
                .font(.callout)
                .plozzForeground(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .plozzFocusableCard(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(title). " + licenses.map(\.label).joined(separator: ", ") + ". \(text)"))
    }

    private func licenseBadge(_ license: PlozzAttributionLicense) -> some View {
        Text(license.label)
            .font(PlozzTypography.font(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(licenseTint(license.family).opacity(0.7))
            )
    }

    private func licenseTint(_ family: PlozzAttributionLicense.Family) -> Color {
        switch family {
        case .gpl:
            Color(red: 0.85, green: 0.25, blue: 0.25)
        case .lgpl:
            Color(red: 0.9, green: 0.45, blue: 0.2)
        case .mit:
            Color(red: 0.2, green: 0.65, blue: 0.35)
        case .apache:
            Color(red: 0.2, green: 0.5, blue: 0.8)
        case .bsd:
            Color(red: 0.4, green: 0.55, blue: 0.7)
        case .cc0:
            Color(red: 0.5, green: 0.5, blue: 0.5)
        case .isc:
            Color(red: 0.3, green: 0.6, blue: 0.5)
        case .ofl:
            Color(red: 0.45, green: 0.45, blue: 0.8)
        case .api:
            Color(red: 0.55, green: 0.4, blue: 0.7)
        }
    }
}

#endif
