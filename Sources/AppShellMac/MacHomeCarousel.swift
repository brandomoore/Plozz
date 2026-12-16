#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import HeroKit
import SharedRendering
import SwiftUI

extension MacLibrary {
    var accountLibraries: [AggregatedLibrary] {
        libraries.map {
            AggregatedLibrary(accountID: account.id, accountName: account.userName, serverName: account.server.name,
                              providerKind: provider.kind, library: $0)
        }
    }

    var homeLibraries: [AggregatedLibrary] {
        ([self] + additional).flatMap { owner in
            owner.accountLibraries.filter { entry in
                !entry.library.isMusic && !entry.isRetiredCollectionShortcut && home.isVisibleOnHome(entry)
            }
        }
    }

    var heroLibraries: [AggregatedLibrary] {
        homeLibraries.filter { $0.library.kind == .movie || $0.library.kind == .series }
    }

    var heroRandomKey: HeroRandomRollStore.Key? {
        let settings = hero.effectiveSettings
        guard active, settings.isActive, settings.isEnabled(.randomFromLibrary) else { return nil }
        let libraries = HeroRandomLibrarySelection.resolve(heroLibraries, settings: settings, isVisible: home.isVisibleOnHome)
        guard !libraries.isEmpty else { return nil }
        return .init(libraries: libraries, limit: settings.maxItems, hideWatched: settings.hideWatched)
    }

    func randomTitles(for key: HeroRandomRollStore.Key) async -> [MediaItem] {
        guard key == heroRandomKey else { return [] }
        let owners = Set(key.libraries.map(\.accountID)).compactMap { source($0) }
        let providers = Dictionary(uniqueKeysWithValues: owners.filter(\.authorized).map { ($0.account.id, $0.provider) })
        let items = await randomRolls.items(for: key) {
            await HeroRandomLibraryLoader.load(libraries: key.libraries, limit: key.limit) { library, limit in
                guard let provider = providers[library.accountID] else { return [] }
                do {
                    let page = try await provider.items(
                        in: library.libraryID, kind: library.kind,
                        page: PageRequest(startIndex: 0, limit: limit, sort: .init(field: .random, direction: .descending))
                    )
                    return page.items.filter { !key.hideWatched || !$0.hasBeenPlayed }
                        .map { $0.taggingSource(library.accountID).taggingLibrary(library.libraryID) }
                } catch {
                    if !Task.isCancelled { PlozzLog.app.error("Could not load random Home titles from a library.") }
                    return []
                }
            }
        }
        guard !Task.isCancelled, key == heroRandomKey else { return [] }
        let authorized = Set(owners.filter(\.authorized).map(\.account.id))
        return items.filter { $0.sourceAccountID.map(authorized.contains) == true }
    }

    func featuredTitles(saved: [MediaItem], random: [MediaItem], retaining selectedID: String? = nil) -> [MediaItem] {
        guard active else { return [] }
        let pool = HeroFreshnessCandidatePool(buckets: [
            .init(source: .continueWatching, items: continuing),
            .init(source: .recentlyAdded, items: recent),
            .init(source: .watchlist, items: saved),
            .init(source: .randomFromLibrary, items: random)
        ])
        return pool.select(settings: hero.effectiveSettings, retaining: selectedID)
    }
}

struct MacHomeSettings: View {
    let library: MacLibrary

    var body: some View {
        @Bindable var hero = library.hero
        @Bindable var home = library.home
        let libraries = library.heroLibraries
        Form {
            Section("Continue Watching") {
                if library.homeLibraries.contains(where: { LibraryHomeRowKind.available(for: $0).contains(.nextUp) }) {
                    Toggle("Include Next Up", isOn: Binding(
                        get: { home.visibility.mergeNextUpIntoContinueWatching },
                        set: home.setMergeNextUpIntoContinueWatching
                    ))
                    .disabled(!home.isGlobalRowEnabled(.continueWatching))
                }
                Picker("Artwork", selection: $home.continueWatchingArtworkStyle) {
                    ForEach(ContinueWatchingArtworkStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("Playback details", selection: Binding(
                    get: { home.continueWatchingPlaybackDetails }, set: home.setContinueWatchingPlaybackDetails
                )) {
                    ForEach(ContinueWatchingPlaybackDetails.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Picker("On click", selection: Binding(
                    get: { home.continueWatchingAction }, set: home.setContinueWatchingAction
                )) {
                    ForEach(ContinueWatchingAction.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            Section("Featured titles") {
                Toggle("Show featured titles", isOn: $hero.settings.isEnabled)
                if hero.settings.isEnabled {
                    Toggle("Hide watched titles", isOn: $hero.settings.hideWatched)
                    Toggle("Show ratings", isOn: $hero.settings.showsRatings)
                    Stepper("Maximum titles: \(hero.settings.maxItems)", value: $hero.settings.maxItems,
                            in: HeroSettings.maxItemsRange)
                    Toggle("Advance automatically", isOn: $hero.settings.autoAdvance)
                    if hero.settings.autoAdvance {
                        Stepper("Change every \(hero.settings.autoAdvanceSeconds) seconds",
                                value: $hero.settings.autoAdvanceSeconds, in: HeroSettings.autoAdvanceRange)
                    }
                }
            }
            if hero.settings.isEnabled {
                Section("Sources") {
                    ForEach(HeroSourceKind.allCases) { source in
                        if source == .continueWatching || source == .recentlyAdded
                            || (source == .randomFromLibrary && !libraries.isEmpty)
                            || (source == .watchlist && library.hasWatchlist) {
                            Toggle(isOn: Binding(get: { hero.settings.isEnabled(source) },
                                                 set: { hero.settings.setEnabled(source, enabled: $0) })) {
                                Text(source.displayName)
                            }
                        }
                    }
                }
                if hero.settings.isEnabled(.randomFromLibrary), !libraries.isEmpty {
                    Section("Random from Library") {
                        let keys = Set(libraries.map(\.key))
                        Toggle("All libraries on Home", isOn: Binding(
                            get: { hero.settings.randomLibraryKeys.isEmpty },
                            set: { hero.settings.randomLibraryKeys = $0 ? [] : keys }
                        ))
                        if !hero.settings.randomLibraryKeys.isEmpty {
                            ForEach(libraries) { entry in
                                Toggle(isOn: Binding(get: { hero.settings.randomLibraryKeys.contains(entry.key) },
                                                     set: { enabled in
                                    if enabled { hero.settings.randomLibraryKeys.insert(entry.key) }
                                    else { hero.settings.randomLibraryKeys.remove(entry.key) }
                                })) {
                                    Text("\(entry.serverName) · \(entry.library.displayName)")
                                }
                                .disabled(hero.settings.randomLibraryKeys.intersection(keys) == [entry.key])
                            }
                        }
                    }
                }
            }
        }
    }
}

struct MacHomeCarousel: View {
    let titles: [MediaItem]
    let settings: HeroSettings
    let obscured: Bool
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.appearsActive) private var active
    @Binding var selectedID: String?
    @State private var visible = false
    @State private var dwellStart = Date()
    @State private var pointer = HeroPointerActivity()
    @FocusState private var focused: Bool

    private struct Dwell: Equatable {
        let start: Date
        let seconds: Int
        let current: String
        let next: String
    }

    var body: some View {
        if let item = titles.first(where: { $0.stablePresentationID == selectedID }) ?? titles.first {
            let index = titles.firstIndex { $0.stablePresentationID == item.stablePresentationID } ?? 0
            let canPage = titles.count > 1 && !obscured && !session.busy
                && !session.choosingServer && !session.importing && session.unlockRequest == nil && session.failure == nil
            let running = canPage && settings.autoAdvance && !reduceMotion && !voiceOver
                && visible && active && !focused && session.player == nil
            let dwell = running && !pointer.isPaused
                ? Dwell(start: dwellStart, seconds: settings.autoAdvanceSeconds, current: item.stablePresentationID,
                        next: titles[(index + 1) % titles.count].stablePresentationID) : nil
            MacHero(item: item, detail: false, pager: titles.count > 1 ? MacHeroPager(
                index: index, titles: titles, spoilers: session.spoilers,
                gauge: pointer.frozenGauge ?? gauge(running: running, at: .now)
            ) { select($0.stablePresentationID) } : nil)
            .overlay {
                if titles.count > 1 {
                    HStack(spacing: 0) {
                        MacHeroArrow(forward: false) { page(from: index, forward: false) }
                        Spacer(minLength: 0)
                        MacHeroArrow(forward: true) { page(from: index, forward: true) }
                    }
                    .padding(.horizontal, DesktopHomeHero.arrowInset)
                    .disabled(!canPage)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                guard canPage, visible, press.modifiers.intersection([.shift, .command, .option, .control]).isEmpty
                else { return .ignored }
                page(from: index, forward: press.key == .rightArrow)
                return .handled
            }
            .focused($focused)
            .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
            .onChange(of: item.stablePresentationID, initial: true) { _, id in
                if selectedID != id { select(id) }
            }
            .onChange(of: running) { _, _ in resetDwell() }
            .onChange(of: settings.autoAdvanceSeconds) { _, _ in resetDwell() }
            .background {
                if running {
                    MacHeroTrackingArea { inside in
                        let now = Date()
                        if inside { pointer.recordMovement(at: now, gauge: gauge(running: true, at: now)) }
                        else { resume(pointer.resume(at: now)) }
                    }
                }
            }
            .task(id: pointer.pauseID) {
                let pause = pointer.pauseID
                while let deadline = pointer.resumeDeadline, pause == pointer.pauseID {
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    guard !Task.isCancelled, pause == pointer.pauseID else { return }
                    resume(pointer.resumeIfIdle(at: .now))
                }
            }
            .task(id: dwell) {
                guard let dwell else { return }
                let deadline = dwell.start.addingTimeInterval(Double(dwell.seconds))
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled, !pointer.isPaused, dwellStart == dwell.start,
                      selectedID == dwell.current else { return }
                select(dwell.next)
            }
        }
    }

    private func gauge(running: Bool, at now: Date) -> HeroGaugeState {
        .resolve(autoAdvance: running, dwellStart: dwellStart,
                 dwellDuration: Double(settings.autoAdvanceSeconds), now: now)
    }

    private func page(from index: Int, forward: Bool) {
        let target = (index + (forward ? 1 : titles.count - 1)) % titles.count
        select(titles[target].stablePresentationID)
    }

    private func select(_ id: String) {
        selectedID = id
        dwellStart = .now
        pointer.resetSlide(at: dwellStart)
    }

    private struct MacHeroArrow: View {
        let forward: Bool
        let action: () -> Void
        @State private var hovered = false
        @FocusState private var focused: Bool

        var body: some View {
            let label = forward ? Text("Next") : Text("Previous")
            Button(action: action) {
                Image(systemName: forward ? "chevron.compact.right" : "chevron.compact.left")
                    .font(.largeTitle)
                    .frame(width: DesktopHomeHero.arrowSize.width, height: DesktopHomeHero.arrowSize.height)
                    .contentShape(.rect)
            }
            .buttonStyle(ArrowStyle(emphasized: hovered || focused))
            .focused($focused)
            .onHover { hovered = $0 }
            .accessibilityIdentifier(forward ? "home-hero-next" : "home-hero-previous")
            .accessibilityLabel(label)
            .help(label)
        }

        private struct ArrowStyle: ButtonStyle {
            let emphasized: Bool
            @Environment(\.themePalette) private var palette
            @Environment(\.colorSchemeContrast) private var contrast
            @Environment(\.accessibilityReduceTransparency) private var opaque
            @Environment(\.legibilityWeight) private var weight
            @Environment(\.isEnabled) private var enabled

            func makeBody(configuration: Configuration) -> some View {
                let active = enabled && (emphasized || configuration.isPressed)
                let solid = opaque || contrast == .increased
                configuration.label
                    .fontWeight(weight == .bold ? .semibold : .regular)
                    .foregroundStyle(active || solid ? Color.white : palette.primaryText.opacity(0.8))
                    .shadow(color: palette.isLight && !active && !solid ? .white : .black.opacity(0.85), radius: 2)
                    .background {
                        if active || solid {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(white: 0.15).opacity(solid || configuration.isPressed ? 1 : 0.55))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                        }
                    }
            }
        }
    }

    private func resume(_ result: HeroPointerActivity.Resumption?) {
        if let result { dwellStart += result.pausedDuration }
    }

    private func resetDwell() {
        pointer.reset()
        dwellStart = .now
    }
}

// Track the whole visible hero, including non-interactive artwork and the gaps between controls.
struct MacHeroTrackingArea: NSViewRepresentable {
    let movement: (Bool) -> Void

    final class Surface: NSView {
        var movement: ((Bool) -> Void)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { movement?(true) }
        override func mouseMoved(with event: NSEvent) { movement?(true) }
        override func mouseExited(with event: NSEvent) { movement?(false) }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                                                                  .mouseEnteredAndExited, .mouseMoved],
                                            owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: Surface, context: Context) { view.movement = movement }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.movement = nil }
}

struct MacHeroProgress: NSViewRepresentable {
    let gauge: HeroGaugeState
    let tint: Color

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(context.coordinator)
        return view
    }

    func makeCoordinator() -> CALayer { CALayer() }

    func updateNSView(_ view: NSView, context: Context) {
        let fill = context.coordinator
        let height = HeroPagingIndicatorMetrics.dotSize
        let width = HeroPagingIndicatorMetrics.activeWidth
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = tint.resolve(in: context.environment).cgColor
        HeroPagingGauge.prepare(fill, height: height, midY: height / 2)
        CATransaction.commit()
        if let remaining = gauge.remaining {
            HeroPagingGauge.animate(fill, from: gauge.fraction, remaining: remaining, trackWidth: width, height: height)
        } else {
            HeroPagingGauge.setStatic(fill, fraction: gauge.fraction, trackWidth: width, height: height)
        }
    }
}
#endif
