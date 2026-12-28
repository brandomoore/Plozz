#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import MediaTransportCore

/// A disc can open another file long after the initial playback negotiation.
/// Keep the viewer check even when a child reader skips playback admission.
struct MacShareResolver: MediaTransportNetworkFileResolving {
    let base: any MediaTransportNetworkFileResolving
    let accountID: String
    let revision: CredentialRevision
    let isCurrent: @MainActor @Sendable () -> Bool

    func withoutPlaybackAdmission() -> any MediaTransportNetworkFileResolving {
        MacShareResolver(base: base.withoutPlaybackAdmission(), accountID: accountID,
                         revision: revision, isCurrent: isCurrent)
    }

    func owns(_ locator: NetworkFileLocator) -> Bool {
        locator.accountID == accountID && locator.sourceID == accountID && locator.credentialRevision == revision
    }

    func resolve(_ locator: NetworkFileLocator) async throws -> MediaTransportResolvedSource {
        try Task.checkCancellation()
        guard owns(locator), await isCurrent() else { throw AppError.accessRestricted }
        try Task.checkCancellation()
        let source = try await base.resolve(locator)
        guard await isCurrent(), !Task.isCancelled else {
            await source.waitForFinalShutdown()
            try Task.checkCancellation()
            throw AppError.accessRestricted
        }
        return source
    }
}

extension MacSession {
    func sharePlayer(for video: PlaybackRequest, title: String, owner: MacLibrary) throws -> MacPlayer { // l10n:content — media title
        guard let root = library, let shares = owner.shares, owner.provider.kind == .mediaShare,
              video.sourceProvider == .mediaShare, video.item.sourceAccountID == nil || video.item.sourceAccountID == owner.account.id
        else { throw AppError.accessRestricted }
        let resolver = MacShareResolver(base: shares.resolver, accountID: owner.account.id,
                                        revision: owner.account.credentialRevision) { [weak self, weak owner, weak root] in
            guard let self, let owner, let root else { return false }
            return !self.switchingProfile && self.authorizesLinks(to: root) &&
                root.source(owner.account.id) === owner && owner.authorized && owner.profileID == self.profileID
        }
        guard let anchor = video.playbackSource?.networkFileAnchor, resolver.owns(anchor),
              resolver.isCurrent() else { throw AppError.accessRestricted }
        var settings = owner.playback.settings
        if video.suppressOrdinaryWatchReporting { settings.identifySongs = false }
        let player = try MacPlayer(share: video, resolver: resolver, title: title, provider: owner.provider,
                                   settings: settings, subtitles: owner.subtitles)
        player.permitsPlaybackReport = resolver.isCurrent
        return player
    }
}
#endif
