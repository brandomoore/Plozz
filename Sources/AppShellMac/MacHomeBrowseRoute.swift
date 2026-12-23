#if os(macOS)
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

/// The navigation path owns the traversal, including while a title is open.
@MainActor @Observable
final class MacHomeBrowseRoute: Hashable {
    nonisolated static func == (lhs: MacHomeBrowseRoute, rhs: MacHomeBrowseRoute) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    let title: Text
    private(set) var model: HomeRowBrowseModel
    let rowID: HomeRowID
    private let accountIDs: Set<String>
    private let accountWide: Bool

    static func supports(_ row: HomePresentationRow) -> Bool {
        guard row.choice.collectionSection == nil,
              row.supportsBrowsing(loadedItemThreshold: DesktopMediaRailLayout.browseThreshold) else { return false }
        switch row.source {
        case .home(let home): return home.kind != .libraries && row.id == home.kind.rowID
        case .library: return row.choice.library != nil || row.choice.serverRow != nil
        case .releases, .liveTV: return false
        }
    }

    init?(row: HomePresentationRow, title: Text, library: MacLibrary, session: MacSession) {
        guard Self.supports(row), session.library === library, session.unlockRequest == nil,
              session.profileID == library.profileID else { return nil }
        let visibility = library.home.visibility
        let owner = row.choice.library?.accountID ?? row.choice.serverRow?.accountID
        let sources = row.id == .global(.watchlist) ? library.customRowAccounts : library.serverFeedAccounts
        let accounts = sources.filter { owner == nil || $0.account.id == owner }
        guard !accounts.isEmpty, visibility.isHomeRowVisible(row.choice) else { return nil }
        if let server = row.choice.serverRow,
           !HomeServerRow.plannedDefinitions(accounts: accounts, visibility: visibility).contains(server) { return nil }
        let ids = Set(accounts.map(\.account.id))
        let snapshot: (@MainActor () -> [MediaItem]?)?
        switch row.id {
        case .global(.continueWatching): snapshot = { [weak library] in library?.continuing }
        case .global(.watchlist): snapshot = { [weak library] in library?.feeds.watchlist ?? [] }
        default: snapshot = nil
        }
        let model = HomeRowBrowseFactory.make(
            row, accounts: accounts, visibility: visibility, libraries: library.homeLibraries,
            identitySources: library.homeIdentitySources, snapshotProvider: snapshot,
            pendingHistory: { [weak library] in
                guard let pending = await library?.trackers?.pendingHomeMutations(), !pending.isEmpty else { return nil }
                let history = HomePendingHistory(pending)
                return { history.dismisses($0) }
            }
        ) { [weak library, weak session] in
            guard let library, let session, session.library === library, session.profileID == library.profileID,
                  session.unlockRequest == nil, library.home.visibility == visibility,
                  ids.allSatisfy({ library.source($0)?.authorized == true }) else { return false }
            if let key = row.id.libraryKey { return library.homeLibraries.contains { $0.key == key } }
            return true
        }
        guard model.scopeIsCurrent else { return nil }
        self.title = title
        self.model = model
        self.rowID = row.id
        accountWide = row.id == .global(.watchlist) || row.id == .global(.continueWatching)
            || row.choice.serverRow?.section.isAccountWideHistory == true
        self.accountIDs = ids
        for id in ids { library.source(id)?.rowBrowsers.add(model) }
    }

    func visibleItems(_ items: [MediaItem], in library: MacLibrary) -> [MediaItem] {
        guard model.scopeIsCurrent else { return [] }
        // Explicit saves and account-wide history are not library discovery.
        let candidates = accountWide ? items : library.visibleSearchItems(items)
        return candidates.filter {
            let catalog = rowID == .global(.watchlist) && $0.watchlistAliasID != nil && !$0.locallyValidatedPlayableSource
            return $0.belongsToHomeAccounts(accountIDs, allowingUntagged: catalog)
        }
    }

    func refreshHistory(in library: MacLibrary) {
        guard !model.scopeIsCurrent else { return }
        let previous = model
        defer { previous.invalidate() }
        guard let renewed = previous.refreshedForHistoryChange(), renewed.scopeIsCurrent else { return }
        model = renewed
        for id in accountIDs { library.source(id)?.rowBrowsers.add(renewed) }
    }
}

struct MacHomeBrowseDestination: View {
    let library: MacLibrary
    let route: MacHomeBrowseRoute

    var body: some View {
        MacRowGrid(library: library, model: route.model, home: route)
            .id(route.model.id)
            .onChange(of: route.model.scopeIsCurrent, initial: true) { _, current in
                if !current { route.refreshHistory(in: library) }
            }
    }
}
#endif
