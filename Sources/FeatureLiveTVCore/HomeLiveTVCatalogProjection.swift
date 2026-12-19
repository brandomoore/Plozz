import CoreModels
import Foundation

@MainActor
public enum HomeLiveTVCatalogProjection {
    /// Keep saved channels even when they fall outside the opening page. The
    /// Home owner needs only a bounded subset, not a second complete catalog.
    package nonisolated static func serverPreview(
        _ channels: [ServerLiveTVChannel], source: LiveTVServerSource, preferences: LiveTVPreferences
    ) throws -> [ServerLiveTVChannel] {
        try Task.checkCancellation()
        let limit = HomeLiveTVSnapshot.maximumCandidateCount
        guard channels.count > limit else { return channels }
        var saved = Set(preferences.favoriteOrder.prefix(limit)).union(preferences.recentChannelIDs)
        let hidden = preferences.hiddenChannelIDs
        if saved.isEmpty && hidden.isEmpty { return Array(channels.prefix(limit)) }
        var result: [ServerLiveTVChannel] = []
        for (index, channel) in channels.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let id = LiveTVServerCatalog.channelID(source: source, nativeID: channel.id)
            let wasSaved = saved.remove(id) != nil
            if !hidden.contains(id), wasSaved || result.count < limit { result.append(channel) }
            if result.count >= limit && saved.isEmpty { break }
        }
        return result
    }

    public static func snapshot(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel,
        profileID: String, authorization: LiveTVSourceAuthorization,
        serverAuthorizationID: String?,
        serverDisplayName: (LiveTVServerSource) -> String = { $0.name },
        serverProvider: LiveTVServerProviderResolver
    ) -> HomeLiveTVSnapshot {
        guard authorization.profileID == profileID, model.preferencesIssue == nil else { return .empty }
        let hidden = model.effectiveHiddenChannelIDs
        return .build(
            recentIDs: model.recentChannelIDs,
            favoriteIDs: model.homeFavoriteChannelIDs,
            fallbackIDs: model.channels.lazy.filter { !hidden.contains($0.id) }
                .prefix(HomeLiveTVSnapshot.maximumCandidateCount).map(\.id)
        ) { id in
            guard !hidden.contains(id), let channel = model.channel(id: id),
                  let sourceID = channel.configuredSourceID else { return nil }
            let sourceName: String
            let accountID: String?
            let routeAuthorizationID: String
            if let reference = imports.serverChannelReferences[id] {
                guard reference.sourceID == sourceID,
                      let source = imports.configuration.servers.first(where: {
                          $0.id == sourceID && $0.accountID == reference.accountID && $0.isEnabled
                      }),
                      let provider = serverProvider(source.accountID),
                      provider.accountID == source.accountID,
                      provider.authorizationID == reference.authorizationID else { return nil }
                sourceName = serverDisplayName(source)
                accountID = source.accountID
                // Independently activated servers can retire without invalidating other accounts.
                routeAuthorizationID = serverAuthorizationID ?? reference.authorizationID
            } else {
                guard let serverAuthorizationID, channel.source == .iptv, authorization.allowsPlaylist(sourceID),
                      let source = imports.configuration.playlists.first(where: {
                          $0.id == sourceID && $0.isEnabled
                      }) else { return nil }
                sourceName = source.name
                accountID = nil
                routeAuthorizationID = serverAuthorizationID
            }
            return HomeLiveTVChannel(
                route: HomeLiveTVRoute(
                    profileID: profileID, channelID: id, sourceID: sourceID, accountID: accountID,
                    sourceAuthorizationID: authorization.identity,
                    serverAuthorizationID: routeAuthorizationID
                ),
                name: channel.name, sourceName: sourceName, number: channel.number,
                logoURL: channel.logoURL, organizationMetadata: channel.organizationMetadata, providerNumber: channel.providerNumber
            )
        }
    }

    public static func accepts(
        _ route: HomeLiveTVRoute, model: LiveTVPrototypeModel,
        imports: LiveTVPrototypeImportModel, profileID: String,
        authorization: LiveTVSourceAuthorization, serverAuthorizationID: String,
        serverProvider: LiveTVServerProviderResolver
    ) -> Bool {
        guard route.profileID == profileID, authorization.profileID == profileID,
              route.sourceAuthorizationID == authorization.identity,
              route.serverAuthorizationID == serverAuthorizationID,
              !model.effectiveHiddenChannelIDs.contains(route.channelID),
              let channel = model.channel(id: route.channelID),
              channel.configuredSourceID == route.sourceID else { return false }
        if let accountID = route.accountID {
            guard let reference = imports.serverChannelReferences[route.channelID],
                  reference.accountID == accountID, reference.sourceID == route.sourceID,
                  let provider = serverProvider(accountID), provider.accountID == accountID,
                  reference.authorizationID == provider.authorizationID else { return false }
            return imports.configuration.servers.contains {
                $0.id == route.sourceID && $0.accountID == accountID && $0.isEnabled
            }
        }
        return channel.source == .iptv && authorization.allowsPlaylist(route.sourceID)
            && imports.configuration.playlists.contains { $0.id == route.sourceID && $0.isEnabled }
    }

    package static func spokenChannels(
        name: String, source: String?, model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel,
        profileID: String, authorization: LiveTVSourceAuthorization, serverAuthorizationID: String,
        serverProvider: LiveTVServerProviderResolver
    ) -> [HomeLiveTVChannel] {
        guard model.preferencesIssue == nil else { return [] }
        let query = LibrarySearchQuery(name)
        let source = source.map(LibrarySearchQuery.init)
        let config = imports.configuration
        return model.unhiddenCatalogChannels.compactMap { channel in
            guard query.text == channel.displayNumber || query.matchesSpokenName(channel.name),
                  let sourceID = channel.configuredSourceID else { return nil }
            let accountID = imports.serverChannelReferences[channel.id]?.accountID
            let label = accountID == nil ? config.playlists.first { $0.id == sourceID }?.name
                : config.servers.first { $0.id == sourceID }?.name
            guard let label, source?.matchesSpokenName(label) != false else { return nil }
            let route = HomeLiveTVRoute(profileID: profileID, channelID: channel.id, sourceID: sourceID,
                                        accountID: accountID, sourceAuthorizationID: authorization.identity,
                                        serverAuthorizationID: serverAuthorizationID)
            guard accepts(route, model: model, imports: imports, profileID: profileID, authorization: authorization,
                          serverAuthorizationID: serverAuthorizationID, serverProvider: serverProvider) else { return nil }
            return HomeLiveTVChannel(route: route, name: channel.name, sourceName: label, number: channel.number,
                                     logoURL: nil, providerNumber: channel.providerNumber)
        }
    }
}
