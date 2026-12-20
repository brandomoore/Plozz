#if os(macOS)
import CoreModels
import FeatureLiveTVCore
import SharedRendering
import SwiftUI

struct MacLiveGuideControls: View {
    let library: MacLibrary

    static func searchIDs(for library: MacLibrary) -> [String] {
        guard !library.liveTVAccounts.isEmpty else { return [] }
        return ["channel-order"] + (hasIPTV(library) ? ["live-clean-channel-names", "live-guide-update"] : [])
    }

    private static func hasIPTV(_ library: MacLibrary) -> Bool {
        library.liveTVAccounts.contains { $0.provider.kind == .iptv }
    }

    var body: some View {
        let catalog = library.liveCatalog
        Picker("Channel order", selection: Binding(
            get: { catalog.viewSettings.sortByName }, set: { catalog.setViewSetting(\.sortByName, to: $0) }
        )) {
            Text("Channel number").tag(false)
            Text("Name").tag(true)
        }
        .macSetting("channel-order")
        if Self.hasIPTV(library) {
            Toggle(isOn: Binding(
                get: { catalog.viewSettings.cleanChannelNames }, set: { catalog.setViewSetting(\.cleanChannelNames, to: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clean channel names")
                    let example = "## UK|NOW TV SPORT U H D 3840P ##"
                    Text(verbatim: catalog.viewSettings.cleanChannelNames ? IPTVChannelName.cleaned(example) : example)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .macSetting("live-clean-channel-names")
            Picker("Refresh while open", selection: Binding(
                get: { catalog.viewSettings.guideUpdateInterval }, set: { catalog.setViewSetting(\.guideUpdateInterval, to: $0) }
            )) {
                ForEach(LiveTVGuideUpdateInterval.allCases, id: \.self) { interval in
                    Text(Self.label(interval)).tag(interval)
                }
            }
            .macSetting("live-guide-update")
        }
    }

    private static func label(_ interval: LiveTVGuideUpdateInterval) -> LocalizedStringResource {
        switch interval {
        case .off: "Off"
        case .hourly: "Every hour"
        case .threeHours: "Every 3 hours"
        case .sixHours: "Every 6 hours"
        case .twelveHours: "Every 12 hours"
        case .daily: "Every 24 hours"
        }
    }
}

struct MacLiveGuideLifecycle: ViewModifier {
    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.scenePhase) private var phase

    static func request(for library: MacLibrary, session: MacSession, phase: ScenePhase) -> MacLiveCatalog.GuideUpdate? {
        guard phase == .active, session.library === library, !session.switchingProfile, !session.offlineMode else { return nil }
        return library.liveCatalog.guideUpdate
    }

    func body(content: Content) -> some View {
        let catalog = library.liveCatalog
        let update = Self.request(for: library, session: session, phase: phase)
        content
            .onReceive(NotificationCenter.default.publisher(for: LiveTVViewSettingsStore.didChange)
                .receive(on: DispatchQueue.main)) { _ in
                catalog.reloadViewSettings()
            }
            .onChange(of: catalog.model.preferencesIssue) {
                if catalog.model.preferencesIssue == nil { catalog.reloadViewSettings() }
            }
            .task(id: update, priority: .utility) {
                if let update { await catalog.updateSavedGuides(update) }
            }
    }
}
#endif
