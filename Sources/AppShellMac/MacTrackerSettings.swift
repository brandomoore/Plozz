#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI
import TrackerRuntime
import TrackerSettingsUI

struct MacTrackerSettings: View {
    let runtime: MacTrackerRuntime
    @State private var selected: SettingsSearchPage?

    init(runtime: MacTrackerRuntime, target: SettingsSearchPage?) {
        self.runtime = runtime
        _selected = State(initialValue: target?.trackerAccount == nil ? nil : target)
    }

    var body: some View {
        @Bindable var playback = runtime.playback
        let pages = runtime.services.pages
        Form {
            if let selected, pages.contains(selected), let account = selected.trackerAccount {
                let controls = TrackerAccountContent(page: selected, services: runtime.services, makeSession: runtime.makeSession)
                Section {
                    if controls.showsConnectOnly {
                        VStack(spacing: 16) {
                            TrackerMark(page: selected, size: 88)
                            MacTrackerTitle(page: selected, name: account.name, alignment: .center)
                                .multilineTextAlignment(.center)
                            controls.macProviderPrimary(defaultAction: false)
                        }
                        .padding(.vertical, 32)
                        .frame(maxWidth: .infinity)
                        .background {
                            RadialGradient(colors: [selected.trackerTint.opacity(0.15), .clear],
                                           center: .init(x: 0.5, y: 0.28), startRadius: 0, endRadius: 200)
                        }
                    } else {
                        HStack(spacing: 16) {
                            TrackerMark(page: selected, size: 64)
                            MacTrackerTitle(page: selected, name: account.name, alignment: .leading)
                        }
                        .padding(8)
                    }
                } header: {
                    Button("Trackers", systemImage: "chevron.backward") { self.selected = nil }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("tracker-back")
                }
                if !controls.showsConnectOnly { controls.id(selected).environment(playback) }
            } else {
                Section {
                    ForEach(pages, id: \.self) { page in
                        if let account = page.trackerAccount {
                            Button { selected = page } label: {
                                MacTrackerRow(page: page, name: account.name, phase: runtime.services.rowPhase(for: page))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("settings-page-\(account.rowID)")
                        }
                    }
                }
                MacSettingsSection(title: "Watch history", systemImage: "clock") {
                    TrackerOnlyWatchHistoryControl(playback: playback)
                    if !playback.settings.trackerOnlyWatchHistory {
                        Toggle("Sync across servers", isOn: $playback.settings.syncWatchAcrossServers)
                            .disabled(runtime.accounts.count < 2)
                            .macSetting("cross-server-watch-sync")
                    }
                }
            }
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .disabled(!runtime.authorized)
        .task(id: selected) {
            guard runtime.authorized, let selected, pages.contains(selected) else { return }
            await runtime.services.refreshAccount(selected)
        }
    }
}

private struct MacTrackerTitle: View {
    let page: SettingsSearchPage
    let name: String
    let alignment: HorizontalAlignment

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            Text(verbatim: name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            if let description = page.trackerDescription {
                Text(description).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MacTrackerRow: View {
    let page: SettingsSearchPage
    let name: String
    let phase: TrackerRowPhase

    var body: some View {
        HStack(spacing: 12) {
            TrackerMark(page: page, size: 34)
            Text(verbatim: name).font(.headline).layoutPriority(1)
            Spacer()
            HStack(spacing: 6) {
                switch phase {
                case .connected: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .error: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                default: EmptyView()
                }
                if phase != .disconnected { phase.summary }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
#endif
