#if os(macOS)
import CoreModels
import MDBListService
import SharedRendering
import SwiftUI
import TrackerRuntime
import TrackerSettingsUI

struct MacTrackerSettings: View {
    let runtime: MacTrackerRuntime
    @Binding var selected: SettingsSearchPage?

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
                    } else {
                        HStack(spacing: 16) {
                            TrackerMark(page: selected, size: 64)
                            MacTrackerTitle(page: selected, name: account.name, alignment: .leading)
                        }
                        .padding(8)
                    }
                }
                if !controls.showsConnectOnly { controls.id(selected).environment(playback) }
                if selected == .mdbList, !playback.settings.trackerOnlyWatchHistory,
                   let activation = runtime.services.mdbList.historyActivationID {
                    MacMDBListTransfers(runtime: runtime, activation: activation).id(activation)
                }
            } else {
                MacSettingsSection(title: "Watch history", systemImage: "clock") {
                    TrackerOnlyWatchHistoryControl(playback: playback)
                    if !playback.settings.trackerOnlyWatchHistory {
                        Toggle("Sync across servers", isOn: $playback.settings.syncWatchAcrossServers)
                            .disabled(runtime.accounts.count < 2)
                            .macSetting("cross-server-watch-sync")
                    }
                }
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
            }
        }
        .toggleStyle(MacSettingsSwitchStyle())
        .disabled(!runtime.authorized)
        .onChange(of: selected) { previous, _ in
            if previous == .mdbList { runtime.services.mdbList.cancelConnect() }
        }
        .onDisappear { if selected == .mdbList { runtime.services.mdbList.cancelConnect() } }
        .task(id: selected) {
            guard runtime.authorized, let selected, pages.contains(selected) else { return }
            await runtime.services.refreshAccount(selected)
        }
    }
}

private struct MacMDBListTransfers: View {
    let runtime: MacTrackerRuntime
    let activation: String
    @State private var transfer: Transfer?

    private enum Transfer: Identifiable {
        case compare, export
        var id: Self { self }
    }

    var body: some View {
        let service = runtime.services.mdbList
        Section {
            Button("Compare watch history") { transfer = .compare }
            if service.makeHistoryExport != nil {
                Button("Export server history") { transfer = .export }
            }
        } footer: {
            Text("Review changes before importing from MDBList or exporting to it.")
        }
        .sheet(item: $transfer) { action in
            VStack {
                HStack {
                    if action == .compare { Text("Compare watch history").font(.headline) }
                    else { Text("Export server history").font(.headline) }
                    Spacer()
                    Button("Done") { transfer = nil }.keyboardShortcut(.cancelAction)
                }
                .padding()
                if runtime.authorized, service.historyActivationID == activation, !runtime.trackerWatchHistory.enabled {
                    if action == .compare {
                        TrackerHistoryImportView { runtime.makeSession(service, purpose: .transfer) }
                    } else if let export = service.makeHistoryExport {
                        TrackerHistoryExportView(summary: "Copies watched movies and episodes, without adding repeat plays.",
                                                 libraryKinds: [.movie, .series], makeSession: export)
                    }
                } else {
                    ContentUnavailableView("Setting unavailable", systemImage: "link")
                }
            }
            .toggleStyle(MacSettingsSwitchStyle())
            .frame(minWidth: 500, idealWidth: 600, minHeight: 380, idealHeight: 560)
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
