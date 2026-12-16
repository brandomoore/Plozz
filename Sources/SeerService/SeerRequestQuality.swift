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

    static func profiles(in details: SeerServiceDetails) -> [Self] {
        details.profiles.map { profile in
            let duplicate = details.profiles.contains { $0.id != profile.id && $0.name == profile.name }
            return Self(
                is4k: details.server.is4k == true, server: details.server, profileID: profile.id,
                profileName: duplicate ? "\(profile.name) #\(profile.id)" : profile.name
            )
        }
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
    func requestServers(isTV: Bool, permissions: SeerRequestPermissions) async throws -> [SeerRequestQuality] {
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
        for server in eligible {
            let is4k = server.is4k == true
            if !permissions.advanced {
                if server.isDefault == true, !result.contains(where: { $0.is4k == is4k }) {
                    result.append(.init(is4k: is4k))
                }
                continue
            }
            let tier = eligible.filter { ($0.is4k == true) == is4k }
            let name = server.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let uniqueName = !name.isEmpty && !tier.contains {
                $0.id != server.id && $0.name?.trimmingCharacters(in: .whitespacesAndNewlines) == name
            }
            result.append(.init(
                is4k: is4k, server: server,
                serverName: tier.count > 1 ? (uniqueName ? name : "\(name) #\(server.id)") : nil
            ))
        }
        return result
    }
}
