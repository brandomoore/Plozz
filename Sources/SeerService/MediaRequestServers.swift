import CoreModels
import CoreNetworking
import Foundation

/// Only the active profile's unlocked, online accounts may advertise requests.
public struct MediaRequestServers: Equatable, Sendable {
    struct Source: Identifiable, Sendable {
        let id: String
        let revision: CredentialRevision
        let label: String
        let provider: any MediaRequestProviding
    }

    let profileID: String
    let sources: [Source]

    public init(profile: Profile, accounts: [ResolvedAccount]) {
        profileID = profile.id
        sources = profile.isKids ? [] : accounts.compactMap { resolved in
            guard let provider = resolved.provider as? any MediaRequestProviding else { return nil }
            let account = resolved.account
            let name = profile.sourceDisplayName(for: account)
            return Source(id: "account:\(account.id):\(account.userID)", revision: resolved.credentialRevision,
                          label: "\(name) · \(account.userName)", provider: provider)
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.profileID == rhs.profileID && lhs.sources.elementsEqual(rhs.sources) {
            $0.id == $1.id && $0.revision == $1.revision && $0.label == $1.label
        }
    }
}

public struct MediaRequestDestination: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String // l10n:content — server and viewer names.
    static let seerr = Self(id: "seerr", label: "Seerr")
}

extension SeerService {
    private var requestPreferenceKey: String? {
        activeProfileID.map { SettingsKey.scoped("com.plozz.requestDestination", namespace: $0) }
    }

    func loadRequestPreference() {
        requestPreference = requestPreferenceKey.flatMap { requestDefaults.string(forKey: $0) }
    }

    public var requestDestinations: [MediaRequestDestination] {
        var result: [MediaRequestDestination] = isConfigured ? [.seerr] : []
        result += requestServers.map { MediaRequestDestination(id: $0.id, label: $0.label) }
        return result
    }

    public var hasRequestDestination: Bool { isConfigured || !requestServers.isEmpty }

    public var preferredRequestDestination: MediaRequestDestination? {
        requestDestinations.first { $0.id == requestPreference }
    }

    /// The browsing server supplies status until a destination is chosen.
    var nativeRequestServer: MediaRequestServers.Source? {
        if let preferred = preferredRequestDestination {
            return requestServers.first { $0.id == preferred.id }
        }
        return isConfigured ? nil : requestServers.first
    }

    public func setRequestDestination(_ id: String?, expectedRevision: UUID) {
        guard expectedRevision == connectionRevision,
              id == nil || requestDestinations.contains(where: { $0.id == id }) else { return }
        rememberRequestDestination(id)
        requestServersChanged()
    }

    func rememberRequestDestination(_ id: String?) {
        guard let key = requestPreferenceKey else { return }
        requestPreference = id ?? Self.askForDestination
        requestDefaults.set(requestPreference, forKey: key)
    }

    public func refreshRequestServers(
        _ scope: MediaRequestServers?,
        current: @escaping @MainActor @Sendable () -> MediaRequestServers?
    ) async {
        synchronizeProfile()
        let refresh = UUID()
        requestServerRefresh = refresh
        if !requestServers.isEmpty, scope != requestServerScope {
            requestServers = []
            requestServersChanged()
        }
        requestServerScope = scope
        guard let scope, scope.profileID == activeProfileID, !scope.sources.isEmpty else { return }
        let valid: @MainActor @Sendable () -> Bool = { [weak self] in
            self?.requestServerRefresh == refresh && self?.activeProfileID == scope.profileID && current() == scope
        }
        requestServersCurrent = valid
        var allowed: [MediaRequestServers.Source] = []
        for source in scope.sources {
            guard !Task.isCancelled, valid() else { return }
            do {
                if try await source.provider.mediaRequestsAllowed() { allowed.append(source) }
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.networking.error("Unable to check media request support: \(HandoffDiagnostics.errorCode(error as? AppError ?? .invalidResponse))")
            }
        }
        guard !Task.isCancelled, valid() else { return }
        let changed = allowed.map(\.id) != requestServers.map(\.id)
        requestServers = allowed
        if changed { requestServersChanged() }
    }

    func submitNativeRequest(
        _ item: MediaItem, seasons: [Int]?, source: MediaRequestServers.Source, picker: UUID?,
        isCurrent: @escaping @MainActor () -> Bool
    ) async -> SeerRequestOutcome {
        let revision = connectionRevision
        let generation = requestAuthorizationGeneration
        let valid: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, !Task.isCancelled, self.connectionRevision == revision,
                  self.requestAuthorizationGeneration == generation,
                  picker == nil || self.requestPickerID == picker,
                  self.requestServersCurrent(), isCurrent() else { return false }
            return self.requestServers.contains { $0.id == source.id && $0.revision == source.revision }
        }
        guard valid() else { return .failure(.cancelled) }
        do {
            let status = try await source.provider.submitMediaRequest(for: item, seasons: seasons, isCurrent: valid)
            guard valid() else { return .failure(.cancelled) }
            return .success(status)
        } catch {
            guard valid(), !(error is CancellationError) else { return .failure(.cancelled) }
            let failure = error as? AppError ?? .invalidResponse
            PlozzLog.networking.error("Server media request failed: \(HandoffDiagnostics.errorCode(failure))")
            return .failure(.mediaServer(failure))
        }
    }
}

/// An active request on one server must not hide another eligible server.
/// Submission still checks the complete selection against a single server.
struct RequestCoverage: Sendable {
    let seerr: SeerClient?
    let servers: [MediaRequestServers.Source]
    let current: @MainActor @Sendable () -> Bool

    func availability(for item: MediaItem) async -> MediaRequestAvailability? {
        guard let type = SeerMapper.requestMediaType(for: item), let id = item.requestTMDbID else { return nil }
        var result: MediaRequestAvailability?
        if let seerr, let details = try? await seerr.mediaDetails(mediaType: type, tmdbID: id) {
            result = SeerMapper.requestAvailability(from: details)
        }
        for source in servers {
            if item.kind == .movie, result?.status.isRequestable == true { break }
            guard !Task.isCancelled, await current() else { return nil }
            do {
                let next = try await source.provider.mediaRequestAvailability(for: item)
                guard !Task.isCancelled, await current() else { return nil }
                guard let existing = result else { result = next; continue }
                if item.kind == .movie {
                    if next.status.isRequestable { result = next }
                } else {
                    result = combining(existing, with: next)
                }
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return nil }
                PlozzLog.networking.error("Server request availability failed: \(HandoffDiagnostics.errorCode(error as? AppError ?? .invalidResponse))")
            }
        }
        return result
    }

    private func combining(_ first: MediaRequestAvailability, with next: MediaRequestAvailability) -> MediaRequestAvailability {
        var result = first
        var seasons = Dictionary(uniqueKeysWithValues: first.canonicalNumberedSeasons.map { ($0.number, $0) })
        for season in next.canonicalNumberedSeasons {
            if seasons[season.number] == nil || (season.isRequestable && seasons[season.number]?.isRequestable != true) {
                seasons[season.number] = season
            }
        }
        result.seasons = seasons.values.sorted { $0.number < $1.number }
        if !result.requestableSeasonNumbers.isEmpty && result.status == .available {
            result.status = .partiallyAvailable
        }
        return result
    }
}
