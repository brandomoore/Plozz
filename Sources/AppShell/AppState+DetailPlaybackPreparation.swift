import AppRuntime
import CoreModels
import EngineTransport
import FeatureHomeCore
import MediaTransportCore
import PlaybackSelectionKit
import ProviderShare

extension AppState {
    var detailPlaybackPreparation: DetailPlaybackPreparationEnvironment {
        DetailPlaybackPreparationEnvironment(
            allowsMultipleVersions: profileSettings.playbackModel.settings.versionSelectionMode == .automatic,
            inventoryProfileID: { [weak self] in self?.profilesModel.activeProfileID },
            playbackItem: { [weak self] item in
                guard let self else { return item }
                return bestSourcePlayItem(
                    item, accounts: self.accountsProviders.resolvedActiveAccounts,
                    identitySources: self.identityIndex.identitySourcesProvider
                )
            },
            prepareFile: { [weak self] item, inventory in await self?.preparePlaybackFile(for: item, in: inventory) },
            discardPreparedFile: { PlaybackFileWarmer.shared.discard() },
            scope: { [weak self] accountID in
                guard let self, self.isActiveProfileAuthorized,
                      let account = self.accountsProviders.resolvedActiveAccounts.first(where: {
                          $0.account.id == accountID
                      })?.account
                else { return nil }
                return DetailPlaybackPreparationScope(
                    webDAVAccount: account,
                    profileID: self.profilesModel.activeProfileID,
                    authorizationID: self.accountsProviders.liveTVAuthorizationID,
                    credentialRevision: self.accountsProviders.credentialRevision(account),
                    isAuthorized: self.isActiveProfileAuthorized
                )
            },
            exactFileRelativePath: { ShareProvider.exactFileRelativePath(for: $0) },
            provider: { [weak self] accountID in
                guard let self, self.isActiveProfileAuthorized else { return nil }
                return self.accountsProviders.resolvedActiveAccounts.first {
                    $0.account.id == accountID
                }?.provider
            },
            reserve: { [weak self] locator, position in
                guard let self, self.isActiveProfileAuthorized else { throw CancellationError() }
                let handle = try self.mediaShare.networkFileResolver.beginPreparation(locator, startPosition: position)
                return DetailPlaybackPreparationReservation(
                    cancel: { handle.cancel() },
                    requestPlaybackHandoff: { handle.requestPlaybackHandoff() }
                )
            }
        )
    }

    private func preparePlaybackFile(for item: MediaItem, in inventory: PreparedPlaybackInventory) async {
        guard isActiveProfileAuthorized else { return }
        let profile = profilesModel.activeProfileID
        let settings = profileSettings.playbackModel.settings
        let externalPlayer = ExternalPlayerSettingsModel.shared
        externalPlayer.migrateIfNeeded(from: settings.externalPlayer)
        guard let file = await PlaybackFilePreparation.originalFile(
            for: item, in: inventory, mode: settings.versionSelectionMode, streaming: nil,
            externalPlayer: externalPlayer.settings,
            preferences: VersionPreferenceStore(namespace: profilesModel.activeNamespace),
            offlineResolver: offlinePlaybackResolver
        ) else { return }
        await PlaybackFileWarmer.shared.warm(file, resolver: authenticatedHTTPResolver) {
            isActiveProfileAuthorized && profilesModel.activeProfileID == profile
        }
    }
}
