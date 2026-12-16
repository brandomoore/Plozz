import CoreModels
import Foundation

/// A choice belongs only to the current request. Server and profile IDs are
/// local to the selected Seerr connection and its Radarr or Sonarr service.
public struct SeerRequestQuality: Identifiable, Sendable {
    public let id = UUID()
    public let is4k: Bool
    public let serverName: String?
    public let profileName: String?
    let server: SeerServiceServer?
    let profileID: Int?

    init(is4k: Bool, server: SeerServiceServer? = nil, profileID: Int? = nil,
         serverName: String? = nil, profileName: String? = nil) {
        self.is4k = is4k
        self.server = server
        self.profileID = profileID
        self.serverName = serverName
        self.profileName = profileName
    }
}

/// Seerr checks request rights separately from the right to override a service.
struct SeerRequestPermissions: Equatable {
    let standard: Bool
    let fourK: Bool
    let advanced: Bool

    init(_ permissions: Int?, isTV: Bool) {
        let bits = permissions ?? 0
        let admin = bits & 2 != 0
        standard = admin || bits & (32 | (isTV ? 524288 : 262144)) != 0
        fourK = admin || bits & (1024 | (isTV ? 4096 : 2048)) != 0
        advanced = admin || bits & (16 | 8192) != 0
    }
}

extension SeerClient {
    func requestQualities(isTV: Bool, permissions: SeerRequestPermissions) async throws -> [SeerRequestQuality] {
        // Ordinary requests keep Seerr's user defaults without querying any services.
        guard permissions.fourK || (permissions.standard && permissions.advanced) else {
            return [.init(is4k: false)]
        }
        let servers = isTV ? try await sonarrServers() : try await radarrServers()
        let eligible = servers.filter {
            $0.is4k == true ? permissions.fourK : permissions.standard
        }
        guard Set(eligible.map(\.id)).count == eligible.count, eligible.allSatisfy({ $0.id >= 0 })
        else { throw AppError.invalidResponse }

        var result: [SeerRequestQuality] = []
        for is4k in [false, true] {
            let tier = eligible.filter { ($0.is4k == true) == is4k }
            if !permissions.advanced {
                if tier.contains(where: { $0.isDefault == true }) {
                    result.append(.init(is4k: is4k))
                }
                continue
            }
            for server in tier.sorted(by: { $0.isDefault == true && $1.isDefault != true }) {
                try Task.checkCancellation()
                let details = try await serviceDetails(isTV: isTV, server: server)
                let profiles = details.profiles.sorted {
                    $0.id == details.server.activeProfileId && $1.id != details.server.activeProfileId
                }
                let name = server.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let uniqueName = !name.isEmpty && !tier.contains {
                    $0.id != server.id && $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) == name
                }
                for profile in profiles {
                    let duplicate = profiles.contains { $0.id != profile.id && $0.name == profile.name }
                    result.append(.init(
                        is4k: is4k, server: details.server, profileID: profile.id,
                        serverName: tier.count > 1 ? (uniqueName ? name : "\(name) #\(server.id)") : nil,
                        profileName: profiles.count > 1 ? (duplicate ? "\(profile.name) #\(profile.id)" : profile.name) : nil
                    ))
                }
            }
        }
        return result
    }
}
