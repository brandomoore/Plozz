#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureSearchCore
import SharedRendering
import SwiftUI

struct MacPersonRoute: Hashable {
    let person: MediaPerson
    let accountID: String
    let nativeIDs: [String: [String]]
    private let activation: ObjectIdentifier
    private let disabled: Set<String>
    var linkID: String { "\(accountID):\(person.id)" }

    @MainActor init(person: MediaPerson, owner: MacLibrary, sources: SearchPersonSources? = nil) {
        self.person = person
        accountID = owner.account.id
        nativeIDs = sources?.nativeIDs ?? [accountID: [person.id]]
        activation = ObjectIdentifier(owner)
        disabled = owner.home.visibility.disabledKeys
    }

    @MainActor func isCurrent(in library: MacLibrary) -> Bool {
        guard let owner = library.source(accountID), ObjectIdentifier(owner) == activation,
              library.home.visibility.disabledKeys == disabled, !person.id.isEmpty,
              nativeIDs[accountID]?.contains(person.id) == true else { return false }
        return nativeIDs.keys.allSatisfy { library.source($0)?.authorized == true }
    }

    @MainActor func information(in library: MacLibrary, isCurrent active: @MainActor () -> Bool) async throws -> MediaPerson? {
        try Task.checkCancellation()
        guard active(), isCurrent(in: library), let owner = library.source(accountID) else { throw AppError.accessRestricted }
        var record = try await owner.provider.person(id: person.id)
        try Task.checkCancellation()
        if record == nil, let externalID = person.externalID, !externalID.isEmpty {
            guard active(), isCurrent(in: library) else { throw AppError.accessRestricted }
            record = await owner.provider.person(externalID: externalID, name: person.name)
        }
        try Task.checkCancellation()
        guard active(), isCurrent(in: library) else { throw AppError.accessRestricted }
        guard var match = record else { return nil }
        guard match.id == person.id || (match.externalID?.isEmpty == false && match.externalID == person.externalID)
        else { throw AppError.invalidResponse }
        match.imageURL = person.imageURL ?? match.imageURL
        return match
    }

    @MainActor func credits(in library: MacLibrary) async throws -> FanoutResult<[MediaItem]> {
        guard isCurrent(in: library) else { throw AppError.accessRestricted }
        let sources = ([library] + library.additional).filter { nativeIDs[$0.account.id] != nil }
        let providers = Dictionary(uniqueKeysWithValues: sources.map { ($0.account.id, $0.provider) })
        let scope = library.discoveryScope
        let serverInfo = sources.map { ResolvedAccount(account: $0.account, provider: $0.provider) }.sourceServerInfo()
        let result = await Fanout.run(sources: sources.map(\.account.id), publication: .completeOnly,
            fetch: { id -> Result<[MediaItem], AppError> in
                guard let provider = providers[id], let handles = nativeIDs[id] else { return .failure(.accessRestricted) }
                do {
                    var credits: [MediaItem] = []
                    for handle in handles {
                        try Task.checkCancellation()
                        var alias = person
                        alias.id = handle
                        let matches = try await provider.libraryCredits(for: alias, own: true, limit: 100,
                                                                       excludingLibraries: scope.disabledLibraryIDs(for: id))
                        credits += matches.filter {
                            [.movie, .series, .episode, .video].contains($0.kind) && !$0.id.isEmpty
                                && $0.locallyValidatedPlayableSource && !$0.opensExternalSource && !$0.isMetadataOnlyEpisode
                                && !$0.isUpcomingUnaired && MacPlayerShelves.belongs($0, to: id)
                                && scope.allows(accountID: id, libraryID: $0.libraryID)
                        }.map { $0.taggingSource(id) }
                    }
                    return .success(credits)
                } catch {
                    return .failure(error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse)
                }
            }, merge: { groups in
                SearchDeduplicator.deduplicate(groups.flatMap { $0 }, serverInfo: { serverInfo[$0] })
            }, onProgress: { _ in })
        try Task.checkCancellation()
        guard isCurrent(in: library) else { throw AppError.accessRestricted }
        return result
    }
}

struct MacPersonCaption<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 6) {
            Text(verbatim: " ").font(.body.weight(.medium)).lineLimit(2, reservesSpace: true)
            Text(verbatim: " ").font(.body).lineLimit(2, reservesSpace: true)
        }
        .hidden()
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { VStack(spacing: 6) { content } }
    }
}

struct MacPersonPortrait: View {
    let person: MediaPerson
    let size: CGFloat

    var body: some View {
        MacArtwork(url: person.imageURL, maxPixels: size > 160 ? 480 : 320, fadeIn: true) { image, unavailable in
            if let image {
                image.resizable().scaledToFill()
            } else if unavailable {
                let initials = person.name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first)
                Text(verbatim: String(initials).uppercased()).font(.system(size: size * 0.34, weight: .semibold))
                    .foregroundStyle(.secondary)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size).background(.quaternary).clipShape(Circle()).accessibilityHidden(true)
    }
}

struct MacBrowseLinks<Route: Hashable, Content: View>: View {
    let key: KeyPath<Route, String>
    var itemIDs: [String]? = nil
    @ViewBuilder let content: (FocusState<String?>.Binding, @escaping (Route) -> Void) -> Content
    @Environment(\.macBrowserPath) private var path
    @State private var origin: (id: String, depth: Int, index: Int?)?
    @FocusState private var focused: String?

    private var returnID: String? {
        guard let origin else { return nil }
        guard let itemIDs, let index = origin.index, !itemIDs.contains(origin.id) else { return origin.id }
        return itemIDs.isEmpty ? nil : itemIDs[min(index, itemIDs.count - 1)]
    }

    private func open(_ route: Route) {
        guard let path, origin == nil || origin?.depth == path.wrappedValue.count else { return }
        let id = route[keyPath: key]
        origin = (id, path.wrappedValue.count, itemIDs?.firstIndex(of: id))
        path.wrappedValue.append(route)
    }

    var body: some View {
        content($focused, open)
            .defaultFocus($focused, returnID, priority: .userInitiated)
            .onChange(of: path?.wrappedValue.count) { _, depth in
                guard let origin, depth == origin.depth else { return }
                focused = returnID
            }
            .onChange(of: focused) { previous, id in
                guard let origin, path?.wrappedValue.count == origin.depth, id != nil else { return }
                if previous == nil { focused = returnID }
                self.origin = nil
            }
    }
}

struct MacPersonLink<Label: View>: View {
    let route: MacPersonRoute
    let focus: FocusState<String?>.Binding
    let open: (MacPersonRoute) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.macBrowserPath) private var path

    var body: some View {
        if path != nil, !route.person.id.isEmpty {
            Button(action: { open(route) }, label: label)
                .modifier(MacBrowseCardInteraction())
                .focusable(true, interactions: .edit)
                .focused(focus, equals: route.linkID)
                .focusEffectDisabled()
                .overlay {
                    if focus.wrappedValue == route.linkID {
                        RoundedRectangle(cornerRadius: 14).strokeBorder(.primary, lineWidth: 2)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .onKeyPress(keys: [.space, .return]) { _ in
                    open(route)
                    return .handled
                }
        } else {
            label()
        }
    }
}

struct MacSearchPeople: View {
    let library: MacLibrary
    let people: [SearchPerson]
    let shouldOpen: (SearchPerson) -> Bool
    @Environment(\.macBrowserPath) private var path

    var body: some View {
        MacBrowseLinks(key: \MacPersonRoute.linkID) { focus, open in
            ForEach(people) { hit in
                if let id = hit.accountID, let owner = library.source(id) {
                    MacPersonLink(route: MacPersonRoute(person: hit.person, owner: owner, sources: hit.sources),
                                  focus: focus, open: { route in
                                      if shouldOpen(hit) { open(route) }
                                  }) {
                        HStack(spacing: 14) {
                            MacPersonPortrait(person: hit.person, size: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: hit.person.name).font(.headline)
                                if let title = hit.distinguishingCredit {
                                    Text(verbatim: title).foregroundStyle(.secondary)
                                }
                                if !library.additional.isEmpty {
                                    Text(verbatim: owner.sourceName).font(.caption).foregroundStyle(.secondary)
                                }
                            }.lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .padding(6)
                        .contentShape(.rect)
                        .accessibilityElement(children: .combine)
                    }
                    .padding(.horizontal, MacPageLayout.inset - 6)
                    .accessibilityIdentifier("search-person-\(hit.id)")
                } else if hit.accountID == nil, let scope = library.searchDiscovery?.audience {
                    Button {
                        guard let path, library.searchDiscovery?.permits(scope) == true, shouldOpen(hit) else { return }
                        path.wrappedValue.append(MacDiscoverRoute(scope: scope, content: .person(
                            hit.person, hit.sources.tmdbID, hit.sources.knownFor
                        )))
                    } label: {
                        HStack(spacing: 14) {
                            MacPersonPortrait(person: hit.person, size: 54)
                            Text(verbatim: hit.person.name).font(.headline)
                            if let credit = hit.distinguishingCredit { Text(verbatim: credit).foregroundStyle(.secondary) }
                            Spacer()
                            Image(systemName: "chevron.forward").accessibilityHidden(true)
                        }.contentShape(.rect)
                    }
                    .modifier(MacBrowseCardInteraction())
                    .padding(.horizontal, MacPageLayout.inset)
                }
            }
        }
    }
}

struct MacPersonHeader: View {
    let person: MediaPerson
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = MacPageLayout.heroTitleSize
    @State private var diameter = Self.portrait
    private static let portrait: CGFloat = 216
    private static let maximumWidth: CGFloat = 810

    var body: some View {
        HStack(spacing: diameter / 5) {
            MacPersonPortrait(person: person, size: diameter).modifier(MacHeroEntrance())
            VStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                Text(verbatim: person.name)
                    .font(.system(size: titleSize, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .modifier(MacHeroEntrance())
                if let summary = person.lifeSummary { Text(verbatim: summary).foregroundStyle(.secondary).modifier(MacHeroEntrance()) }
                if let bio = person.biography, !bio.isEmpty {
                    HStack(alignment: .lastTextBaseline, spacing: DesktopMediaRailLayout.headingSpacing) {
                        MacExpandableText(text: bio.overviewPlainText)
                    }
                    .font(.title3)
                    .lineSpacing(4)
                    .modifier(MacHeroEntrance())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: Self.maximumWidth)
        .onGeometryChange(for: CGFloat.self) {
            ($0.size.width * Self.portrait / Self.maximumWidth).rounded()
        } action: { diameter = $0 }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, MacPageLayout.inset)
        .padding(.bottom, diameter / 5)
    }
}

struct MacFilmographyGrid: View {
    let library: MacLibrary
    let route: MacPersonRoute
    let title: LocalizedStringResource
    let items: [MediaItem]
    @Environment(MacSession.self) private var session

    var body: some View {
        if session.library === library, session.profileID == library.profileID,
           session.unlockRequest == nil, route.isCurrent(in: library) {
            let visible = library.visibleSearchItems(items)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                    MacPageHeader(Text(title), count: visible.count, subtitle: Text(verbatim: route.person.name))
                    MacGrid(items: visible, library: library, captionView: .filmography)
                }.padding(.vertical, MacPageLayout.verticalInset)
            }
        } else {
            ContentUnavailableView("Person unavailable", systemImage: "person.crop.circle")
        }
    }
}

struct MacPersonDetail: View {
    private struct Credits {
        let all: [MediaItem]
        let byRole: [MediaCrewRole: [MediaItem]]

        init(_ items: [MediaItem], route: MacPersonRoute) {
            all = items
            var groups: [MediaCrewRole: [MediaItem]] = [:]
            for item in items {
                guard let account = item.sourceAccountID, let ids = route.nativeIDs[account] else { continue }
                let roles = Set(item.people.compactMap { ids.contains($0.id) ? MediaCrewRole(kind: $0.kind) : nil })
                for role in roles { groups[role, default: []].append(item) }
            }
            byRole = groups.filter { $0.value.count < items.count }
        }
    }

    let library: MacLibrary
    let route: MacPersonRoute
    @State private var record: MediaPerson?
    @State private var recordSettled = false
    @State private var credits: Credits?
    @State private var failure: LocalizedStringResource?
    @State private var retry = 0
    @Environment(MacSession.self) private var session

    private var current: Bool {
        session.library === library && session.profileID == library.profileID
            && session.unlockRequest == nil && route.isCurrent(in: library)
    }

    private func shelf(_ title: LocalizedStringResource, items: [MediaItem]) -> some View {
        MacGrid(items: items, library: library, captionView: .filmography, railTitle: Text(title),
                browse: items.count > DesktopMediaRailLayout.browseThreshold ? .page(.filmography(route, title, items)) : nil)
    }

    var body: some View {
        if current {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MacPageLayout.sectionSpacing) {
                    MacPersonHeader(person: record ?? route.person)
                    Group {
                        if let credits, !credits.all.isEmpty {
                            shelf("Known for", items: credits.all)
                            ForEach(MediaCrewRole.allCases, id: \.self) { role in
                                if let matches = credits.byRole[role] { shelf(role.title, items: matches) }
                            }
                        }
                        if let failure {
                            MacBrowseFailure(message: failure) { retry += 1 }
                        } else if credits == nil {
                            MacCardRail(title: Text("Known for"), customTitle: nil,
                                        loadingCard: .init(captionView: .filmography, showsSubtitle: true)) { _ in EmptyView() }
                        } else if credits?.all.isEmpty == true {
                            ContentUnavailableView("No matching titles in your libraries", systemImage: "film")
                        }
                    }
                    .modifier(MacHeroEntrance(animatesArrival: false))
                }.padding(.vertical, MacPageLayout.verticalInset)
            }
            .modifier(MacPageEntrance(ready: recordSettled))
            .task(id: retry) {
                guard credits == nil || failure != nil else { return }
                if credits?.all.isEmpty == true { credits = nil }
                failure = nil
                do {
                    let result = try await route.credits(in: library)
                    guard current, !Task.isCancelled else { return }
                    credits = Credits(library.visibleSearchItems(result.value), route: route)
                    if !result.failures.isEmpty {
                        failure = result.value.isEmpty ? "Couldn’t load credits." : "Some credits couldn’t load."
                    }
                } catch {
                    guard current, !Task.isCancelled else { return }
                    failure = (error as? AppError)?.userMessage ?? "Couldn’t load credits."
                }
            }
            .task {
                guard record == nil, current else { return }
                defer { recordSettled = true }
                do {
                    let match = try await route.information(in: library) { current }
                    guard current, !Task.isCancelled else { return }
                    record = match
                } catch {
                    if !Task.isCancelled { PlozzLog.networking.error("Person information unavailable.") }
                }
            }
        } else {
            ContentUnavailableView("Person unavailable", systemImage: "person.crop.circle")
        }
    }
}

struct MacExpandableText: View {
    let text: String
    @State private var expanded = false
    @State private var visibleHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        let biography = Text(verbatim: text)
        biography
            .lineLimit(expanded ? nil : 4)
            .textSelection(.enabled)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            .background {
                biography.fixedSize(horizontal: false, vertical: true).hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
            }
        if expanded || fullHeight > visibleHeight {
            Button(expanded ? "Less" : "More") { expanded.toggle() }
                .buttonStyle(.plain)
                .font(.headline)
                .fixedSize()
        }
    }
}
#endif
