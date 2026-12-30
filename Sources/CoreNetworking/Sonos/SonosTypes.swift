import Foundation
import CoreModels

/// A Sonos room (zone) that can be controlled.
public struct SonosPlayer: Sendable, Hashable, Identifiable {
    /// RINCON uuid, e.g. `RINCON_949F3E1A2B3C01400`.
    public let id: String
    public let roomName: String
    public let modelName: String
    /// `ip:port`, e.g. `192.168.1.20:1400`.
    public let host: String
    public let isHomeTheater: Bool
    /// Bonded speakers in the room, e.g. `["Era 300", "Sub 4"]`.
    public let groupMembers: [String]

    public init(
        id: String,
        roomName: String,
        modelName: String,
        host: String,
        isHomeTheater: Bool,
        groupMembers: [String] = []
    ) {
        self.id = id
        self.roomName = roomName
        self.modelName = modelName
        self.host = host
        self.isHomeTheater = isHomeTheater
        self.groupMembers = groupMembers
    }
}

/// A snapshot of what the speaker is doing right now. `nil` means the speaker
/// does not report that value.
public struct SonosLiveState: Sendable, Equatable {
    public var volume: Int
    public var isMuted: Bool
    public var nightMode: Bool?
    public var speechEnhancement: Bool?
    public var surroundLevel: Int?
    public var subLevel: Int?
    /// e.g. "Dolby Atmos"; `nil` when no TV input is active or unknown.
    public var format: String?
    public var speechLevel: Int?
    public var tvDialogSync: Int?
    public var musicSurroundLevel: Int?
    public var bass: Int?
    public var treble: Int?
    public var loudness: Bool?
    public var heightLevel: Int?
    /// Trueplay on / off; `nil` when the speaker does not report it.
    public var trueplay: Bool?
    /// Whether the room has been tuned with Trueplay; `nil` when unknown.
    public var isTrueplayTuned: Bool?
    /// 0 = Ambient, 1 = Full; `nil` when the speaker does not report it.
    public var musicSurroundMode: Int?

    public init(
        volume: Int,
        isMuted: Bool = false,
        nightMode: Bool? = nil,
        speechEnhancement: Bool? = nil,
        surroundLevel: Int? = nil,
        subLevel: Int? = nil,
        format: String? = nil,
        speechLevel: Int? = nil,
        tvDialogSync: Int? = nil,
        musicSurroundLevel: Int? = nil,
        bass: Int? = nil,
        treble: Int? = nil,
        loudness: Bool? = nil,
        heightLevel: Int? = nil,
        trueplay: Bool? = nil,
        isTrueplayTuned: Bool? = nil,
        musicSurroundMode: Int? = nil
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.nightMode = nightMode
        self.speechEnhancement = speechEnhancement
        self.surroundLevel = surroundLevel
        self.subLevel = subLevel
        self.format = format
        self.speechLevel = speechLevel
        self.tvDialogSync = tvDialogSync
        self.musicSurroundLevel = musicSurroundLevel
        self.bass = bass
        self.treble = treble
        self.loudness = loudness
        self.heightLevel = heightLevel
        self.trueplay = trueplay
        self.isTrueplayTuned = isTrueplayTuned
        self.musicSurroundMode = musicSurroundMode
    }

    /// The current value of `setting` as written by `SonosControlling.set`; `nil` if unsupported.
    public func value(for setting: SonosSetting) -> Int? {
        switch setting {
        case .volume: volume
        case .nightMode: nightMode.map { $0 ? 1 : 0 }
        case .speechEnhancement: speechLevel ?? speechEnhancement.map { $0 ? 1 : 0 }
        case .tvDialogSync: tvDialogSync
        case .surroundLevel: surroundLevel
        case .musicSurroundLevel: musicSurroundLevel
        case .subLevel: subLevel
        case .volumeLimit: nil  // Plozz's own ceiling; the speaker has nothing to read
        case .bass: bass
        case .treble: treble
        case .loudness: loudness.map { $0 ? 1 : 0 }
        case .trueplay: isTrueplayTuned == false ? nil : trueplay.map { $0 ? 1 : 0 }
        case .heightLevel: heightLevel
        case .musicSurroundMode: musicSurroundMode
        }
    }
}

public protocol SonosDiscovering: Sendable {
    func discover(timeout: Duration) async throws -> [SonosPlayer]
}

public protocol SonosControlling: Sendable {
    func state(of player: SonosPlayer) async throws -> SonosLiveState
    /// Booleans are 0 / 1.
    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws
    /// Only the level and mute: two small reads, fast enough to poll several times a second.
    func volume(of player: SonosPlayer) async throws -> SonosVolumeReading
    /// Whether this very speaker still answers at its address. The network may have given the address to another one.
    func isPresent(_ player: SonosPlayer) async -> Bool
}

public struct SonosVolumeReading: Sendable, Equatable {
    public var volume: Int
    public var isMuted: Bool
    public init(volume: Int, isMuted: Bool) {
        self.volume = volume
        self.isMuted = isMuted
    }
}

public extension SonosControlling {
    func volume(of player: SonosPlayer) async throws -> SonosVolumeReading {
        let state = try await state(of: player)
        return SonosVolumeReading(volume: state.volume, isMuted: state.isMuted)
    }

    func isPresent(_ player: SonosPlayer) async -> Bool { (try? await volume(of: player)) != nil }
}

public enum SonosError: Error, Sendable, Equatable {
    case invalidHost
    case badResponse
    /// The speaker answered with a UPnP fault (error code, when present).
    case fault(code: Int?)
    case unsupported
}

/// Sends one HTTP request. Abstracted so SOAP handling is testable without a network.
public protocol SonosHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionSonosTransport: SonosHTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SonosError.badResponse }
        return (data, http.statusCode)
    }
}
