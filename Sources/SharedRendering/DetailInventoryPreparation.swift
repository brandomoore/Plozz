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

    package init?(_ item: MediaItem, provider: any MediaProvider, profileID: String) {
        guard provider.kind == .jellyfin, let provider = provider as? any PlaybackInventoryPreparing,
              item.kind == .movie || item.kind == .episode, !item.id.isEmpty,
              item.locallyValidatedPlayableSource, !item.isUpcomingUnaired, !item.isNotInLibraryDiscovery,
              !item.isTrailer, !item.isExtra, !item.isYouTubeTrailer, !item.opensExternalSource,
              item.sourceAccountID == provider.accountID,
              item.selectedSourceAccountID == nil || item.selectedSourceAccountID == provider.accountID else { return nil }
        let source = MediaSourceRef(accountID: provider.accountID, itemID: item.id)
        guard !item.rejectedSourceIDs.contains(source.id),
              item.explicitSourceSelection || item.sources.allSatisfy({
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
    let current: @MainActor () -> DetailInventoryTarget?

    func body(content: Content) -> some View {
        let target = phase == .active ? current()?.id : nil
        content.task(id: target, priority: .utility) {
            guard let target else { return }
            do {
                try await Task.sleep(for: .milliseconds(750))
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

package extension View {
    func detailInventoryPreparation(
        _ current: @escaping @MainActor () -> DetailInventoryTarget?
    ) -> some View {
        modifier(DetailInventoryPreparation(current: current))
    }
}
