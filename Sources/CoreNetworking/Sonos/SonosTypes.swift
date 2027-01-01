import Foundation
import CoreModels

public struct SonosPlayer: Sendable, Hashable, Identifiable {
    public let id: String
    public let roomName: String
    public let modelName: String
    public let host: String
    public let isHomeTheater: Bool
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

public struct SonosLiveState: Sendable, Equatable {
    public var volume: Int
    public var isMuted: Bool
    public var nightMode: Bool?
    public var speechEnhancement: Bool?
    public var surroundLevel: Int?
    public var subLevel: Int?
    public var format: String?
    public var speechLevel: Int?
    public var tvDialogSync: Int?
    public var musicSurroundLevel: Int?
    public var bass: Int?
    public var treble: Int?
    public var loudness: Bool?
    public var heightLevel: Int?
    public var trueplay: Bool?
    public var isTrueplayTuned: Bool?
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

    public func value(for setting: SonosSetting) -> Int? {
        switch setting {
        case .volume: volume
        case .nightMode: nightMode.map { $0 ? 1 : 0 }
        case .speechEnhancement: speechLevel ?? speechEnhancement.map { $0 ? 1 : 0 }
        case .tvDialogSync: tvDialogSync
        case .surroundLevel: surroundLevel
        case .musicSurroundLevel: musicSurroundLevel
        case .subLevel: subLevel
        case .volumeLimit: nil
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
    func set(_ setting: SonosSetting, to value: Int, on player: SonosPlayer) async throws
    func volume(of player: SonosPlayer) async throws -> SonosVolumeReading
    func format(of player: SonosPlayer) async -> String?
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

    func format(of player: SonosPlayer) async -> String? {
        (try? await state(of: player))?.format
    }

    func isPresent(_ player: SonosPlayer) async -> Bool { (try? await volume(of: player)) != nil }
}

public enum SonosError: Error, Sendable, Equatable {
    case invalidHost
    case badResponse
    case responseTooLarge
    case fault(code: Int?)
    case unsupported
}

public protocol SonosHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

public struct URLSessionSonosTransport: SonosHTTPTransport {
    public static let maxResponseBytes = 512 * 1024

    private let session: URLSession
    private let maxBytes: Int

    public init(session: URLSession = .shared, maxBytes: Int = maxResponseBytes) {
        self.session = session
        self.maxBytes = maxBytes
    }

    public func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw SonosError.badResponse }
        if http.expectedContentLength > Int64(maxBytes) {
            throw SonosError.responseTooLarge
        }
        var data = Data()
        if http.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
        }
        for try await byte in bytes {
            if data.count >= maxBytes {
                throw SonosError.responseTooLarge
            }
            data.append(byte)
        }
        return (data, http.statusCode)
    }
}
