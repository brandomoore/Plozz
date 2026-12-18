#if os(macOS)
import CoreModels
import CoreNetworking
import DownloadRuntime
import MediaDownloads
import SwiftUI
import UserNotifications

@MainActor @Observable
final class MacDownloadSettings {
    private let defaults: UserDefaults
    private let policyKey: String
    private let preferencesKey: String
    @ObservationIgnored private var requestingPermission = false
    var preferences: DownloadPreferences { didSet { save(preferences, key: preferencesKey) } }
    var policy: DownloadNetworkPolicy { didSet { save(policy, key: policyKey) } }
    var notice: LocalizedStringResource?

    init(defaults: UserDefaults, profileID: String) {
        self.defaults = defaults
        policyKey = "downloads.policy.\(profileID)"
        preferencesKey = "downloads.preferences.\(profileID)"
        preferences = .load(key: preferencesKey, defaults: defaults)
        do {
            policy = try defaults.data(forKey: policyKey).map {
                try JSONDecoder().decode(DownloadNetworkPolicy.self, from: $0)
            } ?? .default
        } catch {
            policy = .default
            notice = "Couldn’t read download settings. Using defaults."
        }
    }

    private func save(_ value: some Encodable, key: String) {
        do { defaults.set(try JSONEncoder().encode(value), forKey: key) }
        catch { notice = "Couldn’t save download settings." }
    }

    var qualities: [DownloadQuality] {
        var choices: [DownloadQuality] = [.original, .hd1080, .hd720, .sd480]
        if !choices.contains(policy.quality) { choices.append(policy.quality) }
        return choices
    }

    func updateNotifications(for sources: [MacDownloads], requestPermission: Bool) async {
        let catalogs = sources.filter { $0.settings === self && $0.available }
        guard let first = catalogs.first else { return }
        if requestPermission, preferences.notificationsEnabled, !requestingPermission {
            requestingPermission = true
            defer { requestingPermission = false }
            let client = first.notifications.client
            let status = await client.authorizationStatus()
            guard first.available, !Task.isCancelled else { return }
            do {
                var denied = status == .denied
                if status == .notDetermined, preferences.notificationsEnabled {
                    denied = try await !client.requestAuthorization()
                }
                if denied, first.available, preferences.notificationsEnabled {
                    notice = "Allow notifications in System Settings for download alerts."
                }
            } catch {
                if first.available { notice = "Couldn’t request download notifications." }
                return
            }
        }
        // Permission is shared by the app, but each server owns a separate outbox.
        for source in catalogs { await source.notifications.deliverPending() }
    }
}

extension DownloadQuality {
    var macTitle: LocalizedStringResource {
        switch self {
        case .original: "Original"
        case .constrained(let cap): "\(cap.maximumHeight)p · \(Double(cap.maximumVideoBitrateBps) / 1_000_000, format: .number) Mbps"
        }
    }
}

struct MacDownloadPreferences: View {
    @Bindable var settings: MacDownloadSettings
    let session: MacSession
    @State private var speed = 10

    var body: some View {
        Form {
            if OfflineMode.shared.isAvailable {
                Section {
                    Toggle("Offline Mode", isOn: Binding(get: { session.offlineMode }, set: session.setOfflineMode))
                        .disabled(session.player != nil || session.busy).macSetting("offline-mode")
                } footer: { Text("Use only downloaded titles. Transfers and sync pause until you go online.") }
            }
            Section("Downloads") {
                Toggle("Ask Each Time", isOn: $settings.preferences.asksBeforeDownloading).macSetting("downloads-confirm")
                if session.library?.downloadSources.contains(where: { $0.account.server.provider != .mediaShare }) == true {
                    Picker("Default Quality", selection: $settings.policy.quality) {
                        ForEach(settings.qualities, id: \.self) { Text($0.macTitle).tag($0) }
                    }.macSetting("downloads-quality")
                    if case .constrained(let cap) = settings.policy.quality {
                        Picker("Maximum resolution", selection: Binding(get: { cap.maximumHeight }, set: {
                            settings.policy.quality = .constrained(.init(maximumHeight: $0,
                                                                       maximumVideoBitrateBps: cap.maximumVideoBitrateBps))
                        })) {
                            ForEach([480, 720, 1080, 2160], id: \.self) { Text("\($0)p").tag($0) }
                        }.macSetting("downloads-resolution")
                        Stepper("Video bitrate: \(Double(cap.maximumVideoBitrateBps) / 1_000_000, format: .number) Mbps",
                                value: Binding(get: { cap.maximumVideoBitrateBps }, set: {
                            settings.policy.quality = .constrained(.init(maximumHeight: cap.maximumHeight, maximumVideoBitrateBps: $0))
                        }), in: 500_000...80_000_000, step: 500_000).macSetting("downloads-bitrate")
                    }
                }
            }
            Section {
                Toggle("Use Metered Networks", isOn: $settings.policy.allowsExpensiveNetwork).macSetting("downloads-cellular")
                Toggle("Pause in Low Data Mode", isOn: $settings.policy.pausesOnConstrainedNetwork).macSetting("downloads-low-data")
                Toggle("Limit Download Speed", isOn: Binding(
                    get: { settings.policy.maximumBytesPerSecond != nil },
                    set: { settings.policy.maximumBytesPerSecond = $0 ? Int64(speed) * 125_000 : nil }
                )).macSetting("downloads-speed")
                if let bytes = settings.policy.maximumBytesPerSecond {
                    Stepper("Download speed: \(bytes / 125_000) Mbps", value: Binding(
                        get: { Int(bytes / 125_000) },
                        set: { speed = $0; settings.policy.maximumBytesPerSecond = Int64($0) * 125_000 }
                    ), in: 1...1000).macSetting("downloads-custom-speed")
                }
            } header: { Text("Network") } footer: {
                if settings.policy.maximumBytesPerSecond != nil {
                    Text("The limit applies per account. Some converted files require full speed.")
                }
            }
            Section("Notifications") {
                Toggle("Download Complete", isOn: $settings.preferences.notifiesOnStandaloneCompletion).macSetting("downloads-notify-one")
                Toggle("Season or Show Complete", isOn: $settings.preferences.notifiesOnBatchCompletion).macSetting("downloads-notify-batch")
                Toggle("Download Failed", isOn: $settings.preferences.notifiesOnFailure).macSetting("downloads-notify-failure")
            }.onChange(of: settings.preferences) { old, new in
                guard old.notifiesOnStandaloneCompletion != new.notifiesOnStandaloneCompletion ||
                    old.notifiesOnBatchCompletion != new.notifiesOnBatchCompletion ||
                    old.notifiesOnFailure != new.notifiesOnFailure else { return }
                let enabled = (!old.notifiesOnStandaloneCompletion && new.notifiesOnStandaloneCompletion) ||
                    (!old.notifiesOnBatchCompletion && new.notifiesOnBatchCompletion) ||
                    (!old.notifiesOnFailure && new.notifiesOnFailure)
                Task {
                    await settings.updateNotifications(for: session.library?.downloadSources ?? [], requestPermission: enabled)
                }
            }
            if let notice = settings.notice { Text(notice) }
        }
    }
}
#endif
