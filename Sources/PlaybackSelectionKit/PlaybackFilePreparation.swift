import CoreModels

/// Which file Play would open, decided from a version list read ahead of time.
public enum PlaybackFilePreparation {
    /// - Parameter streaming: Nil where the app plays originals and offers no quality choice.
    /// - Returns: Nil whenever Play could open something else: a converted stream,
    ///   another app, a download, or a version the viewer is still going to choose.
    @MainActor
    public static func originalFile(
        for opened: MediaItem, in inventory: PreparedPlaybackInventory,
        mode: PlaybackVersionSelectionMode?, streaming: StreamingPlaybackOptions?,
        externalPlayer: ExternalPlayerSettings, preferences: any VersionPreferenceStoring,
        offlineResolver: (any OfflinePlaybackResolving)? = nil,
        capabilities: MediaCapabilities = .detected()
    ) async -> AuthenticatedHTTPPlaybackLocator? {
        guard streaming?.requiresConversionPolicy != true,
              opened.effectiveExternalPlayer(default: externalPlayer).player == .builtIn,
              !hasOtherEditions(opened),
              await offlineResolver?.localPlaybackURL(for: opened, versionID: opened.selectedVersionID) == nil
        else { return nil }

        var resolved = opened
        resolved.versions = inventory.versions
        let item = PlayerVersionSelection.item(opened: opened, resolved: resolved, authoritativeVersions: true)
        guard case .play(let selected) = PlaybackVersionDecision(
            for: item, mode: mode, preferences: preferences, capabilities: capabilities
        ), selected.id == opened.id, selected.sourceAccountID == opened.sourceAccountID,
           selected.selectedVersion?.isExternalSource != true else { return nil }
        return inventory.originalFileLocator(
            for: selected.selectedVersion?.playbackMediaSourceID ?? selected.selectedVersionID ?? inventory.defaultSourceID
        )
    }

    /// Play also reads these items' versions before it chooses.
    private static func hasOtherEditions(_ item: MediaItem) -> Bool {
        item.sources.contains {
            $0.accountID == item.sourceAccountID && $0.itemID != item.id
                && ($0.kind == nil || $0.kind == item.kind) && !item.rejectedSourceIDs.contains($0.id)
        }
    }
}

/// The one rule for choosing a version, shared by Play and by preparation.
enum PlaybackVersionDecision {
    case play(MediaItem)
    case ask(MediaItem, versions: [MediaVersion], selectedID: String?)
    case unresolved

    init(
        for opened: MediaItem, mode: PlaybackVersionSelectionMode?,
        preferences: any VersionPreferenceStoring, capabilities: MediaCapabilities
    ) {
        var item = opened
        if !item.explicitSourceSelection || (mode == .serverOrder && !item.explicitVersionSelection) {
            item = item.selectingVersion(nil)
        }
        let versions = PlayerVersionSelection.versions(for: item)
        guard versions.count > 1 || (mode == .serverOrder && !versions.isEmpty) else {
            self = .play(item)
            return
        }
        let selectedID = DetailPlaybackSelection.preferredVersionID(
            for: item, versions: versions, versionOverride: nil,
            preferences: preferences, capabilities: capabilities, mode: mode ?? .automatic
        )
        guard let mode, mode != .askEveryTime else {
            self = .ask(item, versions: versions, selectedID: selectedID)
            return
        }
        guard let selectedID, let selected = PlayerVersionSelection.selecting(
            selectedID, in: item, explicit: item.explicitSourceSelection,
            explicitVersion: item.explicitVersionSelection
        ) else {
            self = .unresolved
            return
        }
        self = .play(selected)
    }
}
