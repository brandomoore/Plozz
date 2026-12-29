#if os(iOS)
import AppRuntime
import CoreModels
import EngineTransport
import FeatureHomeCore
import MediaTransportCore
import PlaybackSelectionKit
import ProviderShare

extension PlozziOSAppModel {
    var detailPlaybackPreparation: DetailPlaybackPreparationEnvironment {
        DetailPlaybackPreparationEnvironment(
            allowsMultipleVersions: settings.playback.settings.versionSelectionMode == .automatic,
            inventoryProfileID: { [weak self] in self?.profiles.activeProfileID },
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
                    profileID: self.profiles.activeProfileID,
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
                let handle = try self.mediaShareRuntime.networkFileResolver.beginPreparation(locator, startPosition: position)
                return DetailPlaybackPreparationReservation(
                    cancel: { handle.cancel() },
                    requestPlaybackHandoff: { handle.requestPlaybackHandoff() }
                )
            }
        )
    }

    private func preparePlaybackFile(for item: MediaItem, in inventory: PreparedPlaybackInventory) async {
        guard isActiveProfileAuthorized,
              let provider = accountsProviders.resolvedActiveAccounts.first(where: {
                  $0.account.id == item.sourceAccountID
              })?.provider,
              let path = await PlozziOSStreamingNetwork.current(), !path.isConstrained else { return }
        let connection = StreamingConnection.resolve(network: path.network, locality: provider.connectionLocality)
        guard connection != .cellular else { return }
        let profile = profiles.activeProfileID
        let settings = settings.playback.settings
        let externalPlayer = ExternalPlayerSettingsModel.shared
        externalPlayer.migrateIfNeeded(from: settings.externalPlayer)
        guard let file = await PlaybackFilePreparation.originalFile(
            for: item, in: inventory, mode: settings.versionSelectionMode,
            streaming: settings.streaming.options(for: connection),
            externalPlayer: externalPlayer.settings, preferences: versionPreferences,
            offlineResolver: downloads.offlineResolver
        ) else { return }
        await PlaybackFileWarmer.shared.warm(file, resolver: authenticatedHTTPResolver) {
            isActiveProfileAuthorized && profiles.activeProfileID == profile
        }
    }
}
#endif
