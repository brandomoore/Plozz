import Foundation

public enum NFSError: Error, Equatable, Sendable {
    case connectionFailed(detail: String)
    case timeout
    case cancelled
    case malformedResponse
    case rpcDenied(authError: Bool)
    case rpcUnsupported
    case status(NFSStatus)
    case mountFailed(NFSStatus)
    case representationChanged
    case invalidArgument
}

public enum NFSStatus: Equatable, Sendable {
    case ok
    case perm            // NFS3ERR_PERM     = 1
    case noEntry         // NFS3ERR_NOENT    = 2
    case io              // NFS3ERR_IO       = 5
    case accessDenied    // NFS3ERR_ACCES    = 13
    case notDirectory    // NFS3ERR_NOTDIR   = 20
    case isDirectory     // NFS3ERR_ISDIR    = 21
    case invalidArgument // NFS3ERR_INVAL    = 22
    case nameTooLong     // NFS3ERR_NAMETOOLONG = 63
    case stale           // NFS3ERR_STALE    = 70
    case notSupported    // NFS3ERR_NOTSUPP  = 10004
    case serverFault     // NFS3ERR_SERVERFAULT = 10006
    case other(UInt32)

    init(rawValue: UInt32) {
        switch rawValue {
        case 0: self = .ok
        case 1: self = .perm
        case 2: self = .noEntry
        case 5: self = .io
        case 13: self = .accessDenied
        case 20: self = .notDirectory
        case 21: self = .isDirectory
        case 22: self = .invalidArgument
        case 63: self = .nameTooLong
        case 70: self = .stale
        case 10004: self = .notSupported
        case 10006: self = .serverFault
        default: self = .other(rawValue)
        }
    }
}
