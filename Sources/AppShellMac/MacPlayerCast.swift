#if os(macOS)
import CoreModels
import CoreNetworking
import SharedRendering
import SwiftUI

struct MacPlayerCastDetail: View {
    let model: MacPlayerShelves
    let route: MacPersonRoute
    let viewport: CGFloat
    let canPlay: Bool
    let spoilers: SpoilerSettings
    let back: () -> Void
    @FocusState private var backFocused: Bool
    @State private var record: MediaPerson?
    @State private var credits: [MediaItem]?
    @State private var failure: AppError?
    @State private var retry = 0

    var body: some View {
        let root = failure?.deniesLibraryAccess == true ? nil : model.castRoot(for: route)
        HStack(alignment: .top, spacing: MacPlayerShelf.spacing) {
            VStack(spacing: MacPlayerShelf.spacing) {
                Button("Back", systemImage: "chevron.backward", action: back)
                    .labelStyle(.iconOnly).help("Back")
                    .buttonStyle(.bordered).buttonBorderShape(.circle)
                    .keyboardShortcut("[", modifiers: .command)
                    .focusable(true, interactions: .edit)
                    .focused($backFocused)
                    .onKeyPress(.return, phases: .down) { _ in back(); return .handled }
                    .accessibilityIdentifier("player-cast-back")
                if root != nil {
                    MacPersonPortrait(person: record ?? route.person, size: MacPlayerShelf.portraitSize)
                }
            }
            if root != nil {
                let identity = MacPlayerCastIdentity(person: route.person, record: record)
                let compact = viewport < DesktopMediaRailLayout.castMaximum * 3
                let width = compact ? viewport - MacPlayerShelf.portraitSize - MacPlayerShelf.spacing : viewport * 0.46
                let titles = MacPlayerCastTitles(credits: credits, failed: failure != nil, viewport: width,
                                                 spoilers: spoilers, canPlay: canPlay, retry: { retry += 1 }) {
                    model.playCredit($0, for: route)
                }
                if compact {
                    ScrollView {
                        VStack(alignment: .leading, spacing: MacPlayerShelf.spacing) {
                            identity
                            titles
                        }
                    }
                } else {
                    ScrollView { identity }
                    titles.frame(width: width)
                }
            } else {
                Text("Person unavailable").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { backFocused = true }
        .task(id: root != nil) {
            if let root { await loadPerson(in: root) }
        }
        .task(id: root == nil ? nil : retry) {
            if let root { await loadCredits(in: root) }
        }
    }

    private func loadPerson(in root: MacLibrary) async {
        guard record == nil, !Task.isCancelled, model.castRoot(for: route) === root else { return }
        do {
            let match = try await route.information(in: root) { model.castRoot(for: route) === root }
            guard !Task.isCancelled, model.castRoot(for: route) === root else { return }
            record = match
        } catch {
            guard !Task.isCancelled, model.castRoot(for: route) === root else { return }
            if let error = error as? AppError, error.deniesLibraryAccess { failure = error }
            PlozzLog.networking.error("Player cast information unavailable.")
        }
    }

    private func loadCredits(in root: MacLibrary) async {
        guard credits == nil, failure?.deniesLibraryAccess != true, !Task.isCancelled,
              model.castRoot(for: route) === root else { return }
        failure = nil
        do {
            let result = try await route.credits(in: root)
            guard !Task.isCancelled, failure?.deniesLibraryAccess != true, model.castRoot(for: route) === root else { return }
            if let error = result.failures[route.accountID] { failure = error; return }
            credits = MacPlayerShelves.playableCredits(root.visibleSearchItems(result.value), excluding: model.item)
        } catch {
            guard !Task.isCancelled, failure?.deniesLibraryAccess != true, model.castRoot(for: route) === root else { return }
            failure = (error as? AppError) ?? .invalidResponse
        }
    }
}

private struct MacPlayerCastIdentity: View {
    let person: MediaPerson
    let record: MediaPerson?

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: person.name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if let role = person.role, !role.isEmpty {
                Text(verbatim: role).font(.headline)
            }
            if let life = record?.lifeSummary ?? person.lifeSummary {
                Text(verbatim: life).font(.subheadline).foregroundStyle(.secondary)
            }
            if let bio = record?.biography ?? person.biography, !bio.isEmpty {
                Text(verbatim: bio.overviewPlainText).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MacPlayerCastTitles: View {
    let credits: [MediaItem]?
    let failed: Bool
    let viewport: CGFloat
    let spoilers: SpoilerSettings
    let canPlay: Bool
    let retry: () -> Void
    let play: (MediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading) {
            Text("Known for").font(.headline).accessibilityAddTraits(.isHeader)
            if failed {
                Text("Couldn’t load credits.").foregroundStyle(.secondary)
                Button("Retry", action: retry)
                    .focusable(true, interactions: .edit)
                    .onKeyPress(.return, phases: .down) { _ in retry(); return .handled }
            } else if let credits {
                if credits.isEmpty {
                    Text("No other playable titles").foregroundStyle(.secondary)
                } else {
                    let width = DesktopMediaRailLayout.width(in: viewport, maximum: DesktopMediaRailLayout.castMaximum,
                                                             leadingInset: 0, spacing: MacPlayerShelf.spacing)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: MacPlayerShelf.spacing) {
                            ForEach(credits, id: \.stablePresentationID) { item in
                                MacPlayerEpisodeCard(item: item, playing: false, spoilers: spoilers) { play(item) }
                                    .frame(width: width)
                                    .focusable(true, interactions: .edit)
                                    .onKeyPress(.return, phases: .down) { _ in play(item); return .handled }
                                    .disabled(!canPlay)
                                    .accessibilityIdentifier("player-cast-credit-\(item.id)")
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .scrollIndicators(.hidden)
                }
            } else {
                ProgressView().controlSize(.small).accessibilityLabel("Loading credits")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
