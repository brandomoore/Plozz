import Foundation

enum NFSProgram {
    static let portmap: UInt32 = 100_000
    static let portmapVersion: UInt32 = 2
    static let mount: UInt32 = 100_005
    static let mountVersion: UInt32 = 3
    static let nfs: UInt32 = 100_003
    static let nfsVersion: UInt32 = 3
}

enum PortmapProcedure {
    static let getPort: UInt32 = 3
    static let protocolTCP: UInt32 = 6
}

enum MountProcedure {
    static let null: UInt32 = 0
    static let mnt: UInt32 = 1
    static let umnt: UInt32 = 3
    static let export: UInt32 = 5
}

enum NFSProcedure {
    static let null: UInt32 = 0
    static let getAttr: UInt32 = 1
    static let lookup: UInt32 = 3
    static let access: UInt32 = 4
    static let read: UInt32 = 6
    static let readDirPlus: UInt32 = 17
    static let fsInfo: UInt32 = 19
}

enum NFSWellKnownPort {
    static let nfs: UInt16 = 2049
    static let portmap: UInt16 = 111
}

public enum NFSFileType: Sendable, Equatable {
    case regular
    case directory
    case symlink
    case other

    init(rawValue: UInt32) {
        switch rawValue {
        case 1: self = .regular
        case 2: self = .directory
        case 5: self = .symlink
        default: self = .other
        }
    }
}

public struct NFSFileHandle: Sendable, Equatable {
    public let bytes: Data
    public init(bytes: Data) { self.bytes = bytes }
}

public struct NFSFileAttributes: Sendable, Equatable {
    public let type: NFSFileType
    public let size: UInt64
    public let fileID: UInt64
    public let fsID: UInt64
    public let modifiedAt: Date
    public let changeToken: String?

    public var isDirectory: Bool { type == .directory }
    public var isRegularFile: Bool { type == .regular }
}

public struct NFSDirectoryEntry: Sendable, Equatable {
    public let name: String
    public let fileID: UInt64
    public let handle: NFSFileHandle?
    public let attributes: NFSFileAttributes?
}

struct NFSReadResult: Sendable, Equatable {
    let data: Data
    let eof: Bool
}

// MARK: - fattr3 / post_op_attr decoding

extension XDRDecoder {
    mutating func decodeFileAttributes() throws -> NFSFileAttributes {
        let type = NFSFileType(rawValue: try decodeUInt32())
        _ = try decodeUInt32()               // mode
        _ = try decodeUInt32()               // nlink
        _ = try decodeUInt32()               // uid
        _ = try decodeUInt32()               // gid
        let size = try decodeUInt64()        // size
        _ = try decodeUInt64()               // used
        _ = try decodeUInt32()               // rdev.specdata1
        _ = try decodeUInt32()               // rdev.specdata2
        let fsID = try decodeUInt64()        // fsid
        let fileID = try decodeUInt64()      // fileid
        _ = try decodeTime()                 // atime changes on reads, not edits
        let mtime = try decodeTime()
        let ctime = try decodeTime()
        let hasChangeEvidence = type == .regular && fileID != 0 && ctime.seconds != 0
            && mtime.nanoseconds < 1_000_000_000 && ctime.nanoseconds < 1_000_000_000
        return NFSFileAttributes(
            type: type,
            size: size,
            fileID: fileID,
            fsID: fsID,
            modifiedAt: Date(timeIntervalSince1970: Double(mtime.seconds) + Double(mtime.nanoseconds) / 1_000_000_000),
            changeToken: hasChangeEvidence
                ? "\(fsID):\(fileID):\(size):\(mtime.seconds).\(mtime.nanoseconds):\(ctime.seconds).\(ctime.nanoseconds)"
                : nil
        )
    }

    mutating func decodePostOpAttributes() throws -> NFSFileAttributes? {
        guard try decodeBool() else { return nil }
        return try decodeFileAttributes()
    }

    mutating func decodePostOpHandle() throws -> NFSFileHandle? {
        guard try decodeBool() else { return nil }
        return NFSFileHandle(bytes: try decodeOpaque(maxLength: 64))
    }

    mutating func decodeFileHandle() throws -> NFSFileHandle {
        NFSFileHandle(bytes: try decodeOpaque(maxLength: 64))
    }

    private mutating func decodeTime() throws -> (seconds: UInt32, nanoseconds: UInt32) {
        try (decodeUInt32(), decodeUInt32())
    }
}
