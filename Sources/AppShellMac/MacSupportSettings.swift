#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import CrashReporting
import DownloadRuntime
import MetadataKit
import SharedRendering
import SwiftUI

extension View {
    func macAppLanguage(_ model: AppLanguageSettingsModel?) -> some View {
        modifier(MacAppLanguage(model: model))
    }
}

private struct MacAppLanguage: ViewModifier {
    let model: AppLanguageSettingsModel?
    @Environment(\.locale) private var inheritedLocale
    @Environment(\.layoutDirection) private var inheritedDirection

    func body(content: Content) -> some View {
        content
            .environment(model)
            .environment(\.locale, model?.locale ?? inheritedLocale)
            .environment(\.layoutDirection, model?.language.isRightToLeft.map {
                $0 ? LayoutDirection.rightToLeft : .leftToRight
            } ?? inheritedDirection)
    }
}

struct MacLanguagePicker: View {
    @Bindable var model: AppLanguageSettingsModel

    var body: some View {
        Picker("Language", selection: $model.language) {
            ForEach(AppLanguage.available()) { language in
                label(for: language).tag(language)
            }
        }
        .macSetting("language")
        .accessibilityIdentifier("settings-language")
    }

    private func label(for language: AppLanguage) -> Text {
        guard let name = language.endonym else { return Text(AppLanguage.systemOptionTitle) }
        if case let .explicit(code) = language, AppLanguage.isInProgress(code) {
            return Text("\(name) (in progress)")
        }
        return Text(verbatim: name)
    }
}

struct MacSupportSettings: View {
    @Environment(MacSession.self) private var session
    static let helpEntries: [SettingsSearchEntry] = [
        .init("report-a-problem", page: .diagnostics, title: "Report a Problem", keywords: "bug GitHub issue"),
        .init("send-feedback", page: .diagnostics, title: "Send Feedback", keywords: "contact email"),
        .init("discord", page: .diagnostics, title: "Join Discord", keywords: "community support")
    ]
    static let searchEntries: [SettingsSearchEntry] = [
        .init("send-diagnostics", page: .diagnostics, title: "Send Diagnostics", keywords: "Report code",
              preferredQueries: ["Report code"]),
        .init("recent-activity", page: .diagnostics, title: "Recent Activity", keywords: "diagnostics logs copy troubleshooting"),
        .init("mac-playback-diagnostics-overlay", page: .diagnostics, title: "Playback Diagnostics Overlay",
              keywords: "video codec bitrate buffer dropped frames memory stats"),
        .init("mac-home-performance-overlay", page: .diagnostics, title: "Home Performance Overlay",
              keywords: "diagnostics FPS hitches thermal memory stats")
    ]

    static let reportURL = AppLinks.repository.appending(path: "issues/new/choose")
    static let feedbackURL = URL(string: "mailto:hello@plozz.app?subject=Plozz%20Feedback")

    @Binding var consent: Bool
    @State private var showingActivity = false

    var body: some View {
        Form {
            MacSettingsSection(title: "Get Help", systemImage: "questionmark.circle") {
                Link("Report a Problem", destination: Self.reportURL).macSetting("report-a-problem")
                if let url = Self.feedbackURL {
                    Link("Send Feedback", destination: url).macSetting("send-feedback")
                }
                Link("Join Discord", destination: AppLinks.discord).macSetting("discord")
            }
            if session.canShareDiagnostics {
                MacDiagnosticSubmission(session: session, configured: session.crashReporter.isConfigured, consent: $consent) { note in
                    session.applyDiagnosticSharing()
                    return await CrashDiagnostics.send(note: note)
                }
                MacSettingsSection(title: "Diagnostics", systemImage: "ladybug") {
                    MacDiagnosticControls()
                    Button("Recent Activity") { showingActivity = true }
                        .macSetting("recent-activity")
                }
            }
        }
        .sheet(isPresented: $showingActivity) { MacRecentActivity() }
    }
}

struct MacAboutSettings: View {
    @Environment(MacSession.self) private var session
    let notes: ReleaseNotesModel
    static let searchEntries: [SettingsSearchEntry] = [
        .init("mac-about", page: .releaseNotes, title: "About", keywords: "Version", preferredQueries: ["Build"]),
        .init("release-notes", page: .releaseNotes, title: "Release Notes", keywords: "updates changes version"),
        .init("attributions", page: .diagnostics, title: "Attributions", keywords: "credits licenses open source acknowledgments"),
        .init("privacy-policy", page: .diagnostics, title: "Privacy Policy", keywords: "data protection")
    ]
    @State private var showingNotes = false
    @State private var showingAttributions = false

    var body: some View {
        let version = AppVersionIdentity.current
        Form {
            Section {
                LabeledContent("Version") { Text(verbatim: version.displayVersion).textSelection(.enabled) }
                    .macSetting("mac-about")
                LabeledContent("Build") { Text(verbatim: version.displayBuild).textSelection(.enabled) }
            }
            Section {
                Button("Release Notes") { showingNotes = true }
                    .macSetting("release-notes")
                if session.canManageProfiles {
                    Toggle("Show release notes on startup", isOn: Binding(
                        get: { notes.showsOnStartup }, set: notes.setShowsOnStartup
                    ))
                    .toggleStyle(MacSettingsSwitchStyle())
                    .macSetting("release-notes-startup")
                }
                Button("Attributions") { showingAttributions = true }
                    .macSetting("attributions")
                Link("Privacy Policy", destination: AppLinks.privacyPolicy).macSetting("privacy-policy")
            }
        }
        .sheet(isPresented: $showingNotes) { MacReleaseNotes(model: notes) }
        .sheet(isPresented: $showingAttributions) { MacAttributions() }
    }
}

extension MacSession {
    struct DiagnosticContext: Equatable {
        let enabled: Bool
        let providers: [String]
    }

    var canShareDiagnostics: Bool {
        canManageProfiles && activeProfile?.isKids == false && viewer?.profileID == profileID
    }

    var diagnosticContext: DiagnosticContext {
        let enabled = diagnosticSharing.isEnabled && canShareDiagnostics && !offlineMode
        return DiagnosticContext(enabled: enabled, providers: enabled ? Set(accounts.map(\.server.provider.displayName)).sorted() : [])
    }

    func applyDiagnosticSharing() {
        let context = diagnosticContext
        let version = AppVersionIdentity.current
        CommunityInsights.shared.observeSettings { [weak self] in
            self?.viewer.map {
                .init(defaults: $0.defaults, namespace: $0.namespace,
                      downloads: DownloadPreferences.insights(profileID: $0.profileID, defaults: $0.defaults))
            }
        }
        crashReporter.apply(enabled: context.enabled, context: .make(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.thatcube.Plozz",
            version: version.marketingVersion, build: version.build, providers: context.providers,
            environment: AppReleaseChannel.current.crashReportEnvironment
        ))
    }
}

extension View {
    @MainActor
    func macDiagnosticConsent(_ session: MacSession, isPresented: Binding<Bool>) -> some View {
        let presented = isPresented.wrappedValue && session.canShareDiagnostics
        return disabled(presented)
            .allowsHitTesting(!presented)
            .accessibilityHidden(presented)
            .overlay {
                if presented {
                    Color.black.opacity(0.3).ignoresSafeArea().accessibilityHidden(true)
                    MacDiagnosticConsent(session: session, isPresented: isPresented)
                        .accessibilityAddTraits(.isModal)
                }
            }
            .onChange(of: session.viewer.map(ObjectIdentifier.init)) { isPresented.wrappedValue = false }
            .onChange(of: session.diagnosticSharing.settings) { isPresented.wrappedValue = false }
            .onChange(of: session.canShareDiagnostics) {
                if !session.canShareDiagnostics { isPresented.wrappedValue = false }
            }
    }
}

private struct MacDiagnosticConsent: View {
    let session: MacSession
    @Binding var isPresented: Bool
    @AppStorage("com.plozz.logo") private var brand = PlozzLogoChoice.standard
    @State private var details = false

    var body: some View {
        VStack(spacing: 20) {
            MacLogo(brand: brand).frame(height: 44)
            Text(SettingsCopy.diagnosticsTitle).font(.title2.bold())
            Text(session.diagnosticSharing.diagnosticsHaveChanged ? SettingsCopy.diagnosticsChanged : SettingsCopy.communityDisclosure)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { choices }.fixedSize(horizontal: true, vertical: false)
                VStack(spacing: 12) { choices }
            }
            .macPageControl()
        }
        .padding(32)
        .frame(maxWidth: 420)
        .background { MacCardSurface() }
        .overlay(alignment: .topTrailing) {
            Button("About Diagnostic Sharing", systemImage: "info.circle") { details = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding()
                .popover(isPresented: $details) {
                    VStack(alignment: .leading, spacing: 14) {
                        MacDiagnosticDetails()
                        Link("Privacy Policy", destination: AppLinks.privacyPolicy)
                    }
                    .padding(20)
                    .frame(width: 360)
                }
        }
        .tint(.primary)
    }

    @ViewBuilder private var choices: some View {
        Button { choose(true) } label: { Text(SettingsCopy.diagnosticsAccept).frame(minWidth: 84) }
            .buttonStyle(MacPromptPrimaryButtonStyle())
        Button { choose(false) } label: { Text(SettingsCopy.diagnosticsDecline).frame(minWidth: 84) }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
    }

    private func choose(_ enabled: Bool) {
        defer { isPresented = false }
        guard session.canShareDiagnostics, session.crashReporter.isConfigured else { return }
        session.diagnosticSharing.isEnabled = enabled
        session.applyDiagnosticSharing()
    }
}

private struct MacDiagnosticDetails: View {
    var body: some View {
        Text(SettingsCopy.sharingChoice)
        Text(SettingsCopy.automaticDiagnostics)
        Text(SettingsCopy.automaticDiagnosticsExclusions)
        Text(SettingsCopy.manualDiagnostics)
        Text(SettingsCopy.publicInsights)
        Text(SettingsCopy.activeCounts)
        if let preview = CommunityInsights.shared.preview {
            Text(verbatim: preview).font(.body.monospaced())
        } else {
            Text(SettingsCopy.emptyCounts)
        }
    }
}

struct MacDiagnosticSubmission: View {
    let session: MacSession
    let configured: Bool
    @Binding var consent: Bool
    let submit: @MainActor (String) async -> DiagnosticSubmission
    @State private var message = ""
    @State private var sending = false
    @State private var result: DiagnosticSubmission?

    var body: some View {
        let note = CrashDiagnostics.normalizedNote(message)
        MacSettingsSection(title: "Send Diagnostics", systemImage: "paperplane") {
            Toggle(isOn: Binding(get: { session.diagnosticSharing.isEnabled }, set: { enabled in
                if enabled {
                    consent = true
                } else {
                    session.diagnosticSharing.isEnabled = false
                    session.applyDiagnosticSharing()
                }
            })) { Text(SettingsCopy.shareDiagnostics) }
            .disabled(!configured)
            .macSetting("diagnostic-sharing")
            DisclosureGroup("View Shared Data") {
                MacDiagnosticDetails()
            }
            if !configured {
                Text(SettingsCopy.diagnosticSharingUnavailable)
            } else if session.offlineMode {
                Text("Offline Mode")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SettingsCopy.diagnosticsMessage)
                    TextField(text: $message, prompt: Text(SettingsCopy.diagnosticsPrompt), axis: .vertical) {
                        Text(SettingsCopy.diagnosticsMessage)
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
                    .disabled(sending)
                    .onChange(of: message) { if !message.isEmpty { result = nil } }
                    if !message.isEmpty, note == nil { Text(SettingsCopy.diagnosticsDescriptionRequired) }
                }
                .padding(.vertical, 4)
                HStack {
                    Text(SettingsCopy.manualDiagnostics).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button {
                        guard let note, !sending, session.diagnosticContext.enabled, let viewer = session.viewer else { return }
                        sending = true
                        result = nil
                        Task {
                            defer { sending = false }
                            guard session.viewer === viewer, session.diagnosticContext.enabled else { return }
                            let delivery = await submit(note)
                            guard session.viewer === viewer, session.diagnosticContext.enabled else { return }
                            if delivery.isSent { message = "" }
                            result = delivery
                        }
                    } label: {
                        if sending { ProgressView().controlSize(.small) }
                        else { Text("Send") }
                    }
                    .disabled(sending || note == nil || !session.diagnosticContext.enabled)
                }
                if !session.diagnosticSharing.isEnabled {
                    Text(SettingsCopy.diagnosticSharingRequired).foregroundStyle(.secondary)
                } else if let result {
                    MacDiagnosticResult(result: result)
                }
            }
        }
        .macSetting("send-diagnostics")
        .onChange(of: session.diagnosticContext.enabled) { result = nil }
    }

}

struct MacDiagnosticResult: View {
    let result: DiagnosticSubmission
    @State private var copied = false

    var body: some View {
        switch result {
        case .failed:
            Text(SettingsCopy.diagnosticSubmissionFailed)
        case .sent(let reference), .unconfirmed(let reference), .reportWithoutMessage(let reference):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Report code")
                    Text(verbatim: reference.code).font(.title2.monospaced().weight(.semibold))
                        .textSelection(.enabled).speechSpellsOutCharacters()
                    Spacer()
                    Button {
                        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
                        copied = NSPasteboard.general.setString(reference.code, forType: .string)
                    } label: { Text(copied ? "Copied" : "Copy code") }
                }
                if case .unconfirmed = result {
                    Text("Couldn’t confirm delivery. Check your connection and try again.")
                } else if case .reportWithoutMessage = result {
                    Text("Diagnostics arrived, but your message wasn’t confirmed. Try again.")
                } else {
                    Text("Include this code in your bug report.")
                }
                Link("Create bug report on GitHub", destination: reference.issueDraftURL)
            }
            .padding(.vertical, 6)
        }
    }
}

struct MacAttributions: View {
    @Environment(\.dismiss) private var dismiss
    @State private var artwork: [PlozzAttribution] = []

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Attributions").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: PlozzAttributions.introduction).foregroundStyle(.secondary)
                    ForEach(PlozzAttributions.entries) { entry in
                        Divider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: entry.title).font(.headline).accessibilityAddTraits(.isHeader)
                            Text(verbatim: entry.detail).fixedSize(horizontal: false, vertical: true)
                            if !entry.licenses.isEmpty {
                                Text(verbatim: entry.licenses.map(\.label).joined(separator: " · "))
                                    .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !artwork.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(artwork) { entry in
                                Divider()
                                Text(verbatim: entry.title).font(.headline).accessibilityAddTraits(.isHeader)
                                Text(verbatim: entry.detail).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 580, minHeight: 320, idealHeight: 520)
        .task { artwork = await CommonsArtwork.shared.attributions() }
    }
}

struct MacLocalDiagnostics {
    let text: String
    let hasActivity: Bool

    init(version: AppVersionIdentity = .current, entries: [PlozzLog.LogEntry] = PlozzLog.recentEntries(limit: 500)) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        hasActivity = !entries.isEmpty
        text = """
        Plozz \(version.displayVersion) (\(version.build))
        macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
        \(PlozzLog.privacyFilteredLogText(entries: entries))
        """
    }

    @MainActor
    func copy(to pasteboard: NSPasteboard) -> Bool {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.setString(text, forType: .string)
    }
}

private struct MacRecentActivity: View {
    @Environment(\.dismiss) private var dismiss
    @State private var report = MacLocalDiagnostics()
    @State private var copied: Bool?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Recent Activity").font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    report = MacLocalDiagnostics()
                    copied = nil
                }
            }
            if report.hasActivity {
                Text("This session’s activity excludes message text. Nothing is sent.")
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: report.text)
                        .font(.system(.callout, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ContentUnavailableView("No Recent Activity", systemImage: "waveform.slash",
                                       description: Text("Activity recorded during this app session will appear here."))
            }
            HStack {
                if let copied {
                    if copied { Text("Copied") } else { Text("Couldn’t copy diagnostics.") }
                }
                Spacer()
                Button("Copy") { copied = report.copy(to: .general) }
                    .disabled(!report.hasActivity)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 560, minHeight: 320, idealHeight: 440)
    }
}

struct MacReleaseArchive: Sendable {
    let mac: [ReleaseNotesVersionGroup]
    let mobile: [ReleaseNotesVersionGroup]
    let television: [ReleaseNotesVersionGroup]

    init(catalog: ReleaseNotesCatalog) {
        mac = catalog.versionGroups(platform: .macOS)
        mobile = catalog.versionGroups(platform: .iOS)
        television = catalog.versionGroups(platform: .tvOS)
    }

    @concurrent static func load(catalog: ReleaseNotesCatalog) async -> Self {
        Self(catalog: catalog)
    }
}

extension MacSession {
    var canPresentReleaseNotes: Bool {
        canPresentStartupSheet && !needsSetup && activeProfile?.isKids == false && canManageProfiles
            && !setupInvitations.hasInvitation && !mediaLinks.active && downloadNotificationID == nil
            && voice.search == nil && cinema.player == nil && versionChoice.prompt == nil && resumeChoice.prompt == nil
    }
}

struct MacStartupReleaseNotes: ViewModifier {
    let session: MacSession

    func body(content: Content) -> some View {
        let ready = session.canPresentReleaseNotes
        content
            .task(id: ready) {
                guard ready, !Task.isCancelled, session.canPresentReleaseNotes else { return }
                session.releaseNotes.prepareForStartup()
            }
            .sheet(isPresented: Binding(
                get: { ready && session.releaseNotes.hasPendingStartupNotes },
                set: { presented in
                    if !presented, session.canPresentReleaseNotes { session.releaseNotes.dismissStartupNotes() }
                }
            )) {
                MacReleaseNotes(model: session.releaseNotes, startup: true)
                    .macAppearance(session.appearance)
            }
    }
}

private struct MacReleaseNotes: View {
    let model: ReleaseNotesModel
    var startup = false
    @Environment(\.dismiss) private var dismiss
    @State private var platform = ReleaseNotesPlatform.iOS
    @State private var archive: MacReleaseArchive?
    @State private var confirmsDisable = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Group {
                    if startup { Text("What’s New in Plozz") } else { Text("Release Notes") }
                }
                .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") {
                    if startup { model.dismissStartupNotes() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
            }
            if startup {
                versions(model.pendingVersionGroups)
                Button("Don’t Show Again") { confirmsDisable = true }
                    .confirmationDialog("Don’t show release notes again?", isPresented: $confirmsDisable, titleVisibility: .visible) {
                        Button("Don’t Show Again", role: .destructive) { model.setShowsOnStartup(false) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("You can still view every release in Settings.")
                    }
            } else if !model.isAvailable {
                ContentUnavailableView("Couldn’t load release notes.", systemImage: "doc.text")
            } else if let archive {
                Picker("Platform", selection: $platform) {
                    if !archive.mac.isEmpty { Text(verbatim: "Mac").tag(ReleaseNotesPlatform.macOS) }
                    Text(verbatim: "iPhone & iPad").tag(ReleaseNotesPlatform.iOS)
                    Text(verbatim: "Apple TV").tag(ReleaseNotesPlatform.tvOS)
                }
                .pickerStyle(.segmented)
                let groups = switch platform {
                case .macOS: archive.mac
                case .iOS: archive.mobile
                case .tvOS: archive.television
                }
                if groups.isEmpty {
                    ContentUnavailableView("No Release Notes", systemImage: "doc.text")
                } else {
                    versions(groups).id(platform)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 560, minHeight: 320, idealHeight: 480)
        .task {
            guard !startup, model.isAvailable else { return }
            let result = await MacReleaseArchive.load(catalog: model.catalog)
            guard !Task.isCancelled else { return }
            if !result.mac.isEmpty { platform = .macOS }
            archive = result
        }
    }

    private func versions(_ groups: [ReleaseNotesVersionGroup]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading) {
                if startup, model.pendingFeaturedContent == .discord {
                    Link("Join Discord", destination: AppLinks.discord)
                }
                ForEach(groups) { group in MacReleaseVersion(group: group) }
            }
            .textSelection(.enabled)
        }
    }
}

private struct MacReleaseVersion: View {
    let group: ReleaseNotesVersionGroup

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: group.version).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(group.sections) { section in
                Text(verbatim: section.category.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(section.items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: "•").accessibilityHidden(true)
                        Text(verbatim: item.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
        }
    }
}
#endif
