import Foundation

enum RPCConstants {
    static let version: UInt32 = 2

    static let call: UInt32 = 0
    static let reply: UInt32 = 1

    static let messageAccepted: UInt32 = 0
    static let messageDenied: UInt32 = 1

    static let success: UInt32 = 0
    static let programUnavailable: UInt32 = 1
    static let programMismatch: UInt32 = 2
    static let procedureUnavailable: UInt32 = 3
    static let garbageArgs: UInt32 = 4
    static let systemError: UInt32 = 5

    static let rpcMismatch: UInt32 = 0
    static let authError: UInt32 = 1

    static let authNone: UInt32 = 0
    static let authUnix: UInt32 = 1
}

struct AuthUnixCredential: Sendable, Equatable {
    var stamp: UInt32
    var machineName: String
    var uid: UInt32
    var gid: UInt32
    var auxiliaryGIDs: [UInt32]

    static let `default` = AuthUnixCredential(
        stamp: 0,
        machineName: "plozz",
        uid: 0,
        gid: 0,
        auxiliaryGIDs: []
    )

    func encodedBody() -> Data {
        var encoder = XDREncoder()
        encoder.encode(stamp)
        encoder.encodeString(machineName)
        encoder.encode(uid)
        encoder.encode(gid)
        encoder.encode(UInt32(auxiliaryGIDs.count))
        for gid in auxiliaryGIDs {
            encoder.encode(gid)
        }
        return encoder.data
    }
}

enum RPCCredential: Sendable, Equatable {
    case none
    case unix(AuthUnixCredential)

    fileprivate var flavor: UInt32 {
        switch self {
        case .none: return RPCConstants.authNone
        case .unix: return RPCConstants.authUnix
        }
    }

    fileprivate var body: Data {
        switch self {
        case .none: return Data()
        case .unix(let credential): return credential.encodedBody()
        }
    }
}

/// Only one exchange may be outstanding per connection because replies are not demultiplexed by
/// XID.
protocol RPCConnection: Sendable {
    func exchange(_ message: Data) async throws -> Data
    func close() async
}

struct RPCClient: Sendable {
    let connection: any RPCConnection

    private static func nextXID() -> UInt32 {
        UInt32(truncatingIfNeeded: UInt64(Date().timeIntervalSince1970 * 1000)) &+ UInt32.random(in: 0...UInt32.max)
    }

    func call(
        program: UInt32,
        version: UInt32,
        procedure: UInt32,
        credential: RPCCredential,
        arguments: Data
    ) async throws -> XDRDecoder {
        let xid = Self.nextXID()

        var encoder = XDREncoder()
        encoder.encode(xid)
        encoder.encode(RPCConstants.call)
        encoder.encode(RPCConstants.version)
        encoder.encode(program)
        encoder.encode(version)
        encoder.encode(procedure)
        encoder.encode(credential.flavor)
        encoder.encodeOpaque(credential.body)
        encoder.encode(RPCConstants.authNone)
        encoder.encodeOpaque(Data())
        encoder.data.append(arguments)

        let replyData = try await connection.exchange(encoder.data)
        var decoder = XDRDecoder(replyData)

        let replyXID = try decoder.decodeUInt32()
        guard replyXID == xid else { throw NFSError.malformedResponse }
        let messageType = try decoder.decodeUInt32()
        guard messageType == RPCConstants.reply else { throw NFSError.malformedResponse }

        let replyStat = try decoder.decodeUInt32()
        if replyStat == RPCConstants.messageDenied {
            let rejectStat = try decoder.decodeUInt32()
            throw NFSError.rpcDenied(authError: rejectStat == RPCConstants.authError)
        }
        guard replyStat == RPCConstants.messageAccepted else {
            throw NFSError.malformedResponse
        }

        _ = try decoder.decodeUInt32()          // verf flavor
        _ = try decoder.decodeOpaque()          // verf body
        let acceptStat = try decoder.decodeUInt32()
        if acceptStat == RPCConstants.systemError { throw NFSError.status(.serverFault) }
        guard acceptStat == RPCConstants.success else {
            throw NFSError.rpcUnsupported
        }
        return decoder
    }

    func close() async {
        await connection.close()
    }
}

enum RPCRecordMarking {
    static let lastFragmentFlag: UInt32 = 0x8000_0000
    static let lengthMask: UInt32 = 0x7fff_ffff

    static func frame(_ message: Data) -> Data {
        var header = XDREncoder()
        header.encode(lastFragmentFlag | (UInt32(message.count) & lengthMask))
        var framed = header.data
        framed.append(message)
        return framed
    }

    static func parseHeader(_ header: UInt32) -> (isLast: Bool, length: Int) {
        (header & lastFragmentFlag != 0, Int(header & lengthMask))
    }
}
