import CoreModels
import CoreNetworking
import SwiftUI

package struct DetailInventoryTarget: Sendable {
    package struct ID: Equatable, Sendable {
        let itemID: String
        let kind: MediaItemKind
        let accountID: String
        let serverID: String
        let userID: String
        let revision: CredentialRevision
        let profileID: String
    }
    package let id: ID
    let provider: any PlaybackInventoryPreparing

    /// - Parameter isRouted: The item is exactly what Play opens, with its server
    ///   already chosen, so other servers' copies don't make it ambiguous.
    package init?(
        _ item: MediaItem, provider: any MediaProvider, profileID: String, isRouted: Bool = false
    ) {
        guard provider.kind == .jellyfin, let provider = provider as? any PlaybackInventoryPreparing,
              item.kind == .movie || item.kind == .episode, !item.id.isEmpty,
              item.locallyValidatedPlayableSource, !item.isUpcomingUnaired, !item.isNotInLibraryDiscovery,
              !item.isTrailer, !item.isExtra, !item.isYouTubeTrailer, !item.opensExternalSource,
              item.sourceAccountID == provider.accountID,
              item.selectedSourceAccountID == nil || item.selectedSourceAccountID == provider.accountID else { return nil }
        let source = MediaSourceRef(accountID: provider.accountID, itemID: item.id)
        guard !item.rejectedSourceIDs.contains(source.id),
              isRouted || item.explicitSourceSelection || item.sources.allSatisfy({
                  $0.id == source.id || item.rejectedSourceIDs.contains($0.id)
              }) else { return nil }
        id = ID(itemID: item.id, kind: item.kind, accountID: provider.accountID,
                serverID: provider.session.server.id, userID: provider.session.userID,
                revision: provider.credentialRevision, profileID: profileID)
        self.provider = provider
    }
}

private struct DetailInventoryPreparation: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let delay: Duration
    let current: @MainActor () -> DetailInventoryTarget?

    func body(content: Content) -> some View {
        let target = phase == .active ? current()?.id : nil
        content.task(id: target, priority: .utility) {
            guard let target else { return }
            do {
                try await Task.sleep(for: delay)
                guard let live = current(), live.id == target, !OfflineMode.shared.isEnabled else { return }
                try await live.provider.preparePlaybackInventory(id: target.itemID, kind: target.kind)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled {
                    PlozzLog.playback.debug("Detail inventory unavailable; explicit discovery remains required.")
                }
            }
        }
    }
}

package enum HeroInventoryPreparation {
    /// Long enough that paging through slides prepares only the one settled on.
    package static let delay = Duration.milliseconds(500)
}

package extension View {
    func detailInventoryPreparation(
        after delay: Duration = .milliseconds(250),
        _ current: @escaping @MainActor () -> DetailInventoryTarget?
    ) -> some View {
        modifier(DetailInventoryPreparation(delay: delay, current: current))
    }
}
