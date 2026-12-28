#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

extension AggregatedLibrary {
    func trailerPath(_ path: [CinemaTrailerFolder.Child]) -> String {
        var parts = [serverName]
        if library.synthesizedName != .browseFiles, library.title != serverName {
            parts.append(library.title)
        }
        return (parts + path.map(\.title)).joined(separator: " › ")
    }
}

struct TrailerFolderSources: View {
    @Binding var selection: CinemaTrailerFolder?
    #if os(tvOS)
    @Environment(\.settingsPageContext) private var context
    @SettingsPageDismiss private var dismiss
    #else
    let dismiss: () -> Void
    #endif
    @Environment(\.cinemaPreviewSupport) private var support

    var body: some View {
        GroupedSettingsPage(title: "Trailer folder", backIdentifier: "trailer-sources-back") {
            SettingsSectionGroup {
                SettingsCheckableRow(title: Text("None"), isChecked: selection == nil, usesGroupInsets: true) {
                    finish(nil)
                }
                ForEach(support?.trailerFolders ?? []) { root in
                    if let source = support?.folderAccounts[root.accountID] {
                        SettingsPageLink {
                            TrailerFolderBrowser(
                                root: root, account: source.account, path: [],
                                selected: selection, onSelect: finish
                            )
                        } label: {
                            SettingsDisclosureLabel {
                                Label {
                                    Text(verbatim: root.trailerPath([]))
                                } icon: {
                                    Image(systemName: "externaldrive.connected.to.line.below")
                                }
                            } value: {
                                if selection?.libraryKey == root.key { Image(systemName: "checkmark") }
                            }
                        }
                        .settingsActionRow()
                        .accessibilityIdentifier("trailer-source-\(root.key)")
                    }
                }
            }
            Text("Choose a folder containing only trailers. For movie actions, end each filename with a movie ID, like [tmdb-123].")
                .settingsHelperText()
        }
    }

    private func finish(_ folder: CinemaTrailerFolder?) {
        selection = folder
        #if os(tvOS)
        if let context { return context.dismissSubtree() }
        #endif
        dismiss()
    }
}

struct TrailerFolderBrowser: View {
    let root: AggregatedLibrary
    let account: Account
    let path: [CinemaTrailerFolder.Child]
    let selected: CinemaTrailerFolder?
    let onSelect: (CinemaTrailerFolder) -> Void
    @Environment(\.cinemaPreviewSupport) private var support
    @State private var folders: [CinemaTrailerFolder.Child] = []
    @State private var includeSubfolders = false
    @State private var offset = 0
    @State private var retry = 0
    @State private var state: LoadState<MediaPage> = .idle

    private var source: ResolvedAccount? {
        guard let support, support.trailerFolders.contains(root),
              let resolved = support.folderAccounts[root.accountID], resolved.account == account else { return nil }
        return resolved
    }

    var body: some View {
        GroupedSettingsPage(
            verbatim: path.last?.title ?? root.serverName, backIdentifier: "trailer-folder-back"
        ) {
            if let source {
                Text(verbatim: root.trailerPath(path)).settingsHelperText()
                if state.value != nil, root.library.synthesizedName != .browseFiles || !path.isEmpty {
                    SettingsSectionGroup {
                        Button {
                            onSelect(.init(libraryKey: root.key, path: path, includeSubfolders: includeSubfolders))
                        } label: {
                            Label("Use this folder", systemImage: "checkmark.circle")
                        }
                        .settingsActionRow()
                        .accessibilityIdentifier("trailer-folder-use")
                        Toggle("Include subfolders", isOn: $includeSubfolders)
                            .accessibilityIdentifier("trailer-folder-recursive")
                    }
                }
                SettingsSectionGroup {
                    ForEach(folders) { child in
                        SettingsPageLink {
                            TrailerFolderBrowser(
                                root: root, account: account, path: path + [child],
                                selected: selected, onSelect: onSelect
                            )
                        } label: {
                            SettingsDisclosureLabel {
                                Label { Text(verbatim: child.title) } icon: { Image(systemName: "folder") }
                            }
                        }
                        .settingsActionRow()
                    }
                    switch state {
                    case .idle, .loading:
                        ProgressView("Loading folders…")
                    case .failed(let error):
                        Text(error.userMessage).settingsHelperText()
                        Button("Retry") { retry += 1 }.settingsActionRow()
                    case .loaded(let page) where page.hasMore:
                        Button("Show more") { offset = page.endIndex }.settingsActionRow()
                    case .loaded, .empty:
                        if folders.isEmpty {
                            Text("No subfolders").settingsHelperText()
                        }
                    }
                }
                .task(id: [offset, retry]) { await load(source) }
            } else {
                Text("Folder unavailable. Choose another source.").settingsHelperText()
            }
        }
    }

    private func load(_ source: ResolvedAccount) async {
        guard state.value?.startIndex != offset else { return }
        state = .loading
        do {
            let container = path.last?.id ?? CinemaTrailerFolder.rootID(root.library, provider: source.provider)
            let page = try await source.provider.items(in: container, kind: .folder, page: .init(startIndex: offset, limit: 200))
            try Task.checkCancellation()
            guard page.startIndex == offset, !page.hasMore || page.endIndex > offset else { throw AppError.invalidResponse }
            let children = CinemaTrailerFolder.children(in: page, accountID: account.id, libraryID: root.library.id)
            var seen = Set(path.map(\.id) + folders.map(\.id) + [CinemaTrailerFolder.rootID(root.library, provider: source.provider)])
            for child in children where child.kind == .folder && seen.insert(child.id).inserted {
                folders.append(.init(id: child.id, title: child.title))
            }
            if offset == 0, selected?.libraryKey == root.key, selected?.path == path {
                includeSubfolders = selected?.includeSubfolders == true
            }
            state = .loaded(page)
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error as? AppError ?? .serverUnreachable)
        }
    }
}
#endif
