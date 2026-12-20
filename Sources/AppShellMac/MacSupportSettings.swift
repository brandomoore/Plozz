#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import SharedRendering
import SwiftUI

extension View {
    func macAppLanguage(_ model: AppLanguageSettingsModel?) -> some View {
        modifier(MacAppLanguage(model: model))
    }
}

// The main window and Settings are independent scenes. Neither owns the viewer’s model.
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
    let notes: ReleaseNotesModel
    static let searchEntries: [SettingsSearchEntry] = [
        .init("report-a-problem", page: .diagnostics, title: "Report a Problem", keywords: "bug GitHub issue"),
        .init("send-feedback", page: .diagnostics, title: "Send Feedback", keywords: "contact email"),
        .init("discord", page: .diagnostics, title: "Join Discord", keywords: "community support"),
        .init("recent-activity", page: .diagnostics, title: "Recent Activity", keywords: "diagnostics logs copy troubleshooting"),
        .init("mac-playback-diagnostics-overlay", page: .diagnostics, title: "Playback Diagnostics Overlay",
              keywords: "video codec bitrate buffer dropped frames memory stats"),
        .init("mac-home-performance-overlay", page: .diagnostics, title: "Home Performance Overlay",
              keywords: "diagnostics FPS hitches thermal memory stats"),
        .init("release-notes", page: .releaseNotes, title: "Release Notes", keywords: "updates changes version"),
        .init("attributions", page: .diagnostics, title: "Attributions", keywords: "credits licenses open source acknowledgments"),
        .init("privacy-policy", page: .diagnostics, title: "Privacy Policy", keywords: "data protection")
    ]

    // Never put a diagnostic payload into a browser URL or an email draft.
    static let reportURL = AppLinks.repository.appending(path: "issues/new/choose")
    static let feedbackURL = URL(string: "mailto:hello@plozz.app?subject=Plozz%20Feedback")

    @State private var showingActivity = false
    @State private var showingNotes = false
    @State private var showingAttributions = false

    var body: some View {
        let version = AppVersionIdentity.current
        Form {
            MacSettingsSection(title: "Get Help", systemImage: "questionmark.circle") {
                Link("Report a Problem", destination: Self.reportURL).macSetting("report-a-problem")
                if let url = Self.feedbackURL {
                    Link("Send Feedback", destination: url).macSetting("send-feedback")
                }
                Link("Join Discord", destination: AppLinks.discord).macSetting("discord")
            }
            MacSettingsSection(title: "Diagnostics", systemImage: "ladybug") {
                MacDiagnosticControls()
                LabeledContent("Version") { Text(verbatim: version.displayVersion) }
                LabeledContent("Build") { Text(verbatim: version.displayBuild) }
                Button("Recent Activity") { showingActivity = true }
                    .macSetting("recent-activity")
            }
            MacSettingsSection(title: "About", systemImage: "info.circle") {
                Button("Release Notes") { showingNotes = true }
                    .macSetting("release-notes")
                Toggle("Show release notes on startup", isOn: Binding(
                    get: { notes.showsOnStartup }, set: notes.setShowsOnStartup
                ))
                .macSetting("release-notes-startup")
                Button("Attributions") { showingAttributions = true }
                    .macSetting("attributions")
                Link("Privacy Policy", destination: AppLinks.privacyPolicy).macSetting("privacy-policy")
            }
        }
        .sheet(isPresented: $showingActivity) { MacRecentActivity() }
        .sheet(isPresented: $showingNotes) { MacReleaseNotes(model: notes) }
        .sheet(isPresented: $showingAttributions) { MacAttributions() }
    }
}

struct MacAttributions: View {
    @Environment(\.dismiss) private var dismiss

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
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        }
        .padding()
        .frame(minWidth: 480, idealWidth: 580, minHeight: 320, idealHeight: 520)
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
                    // A setup or playback presentation can preempt this sheet without reading it.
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
