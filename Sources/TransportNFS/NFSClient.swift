import Foundation

public struct NFSClient: Sendable {
    private let host: String
    private let credential: AuthUnixCredential
    private let nfsPortOverride: UInt16?
    private let timeout: Duration
    private let connectionFactory: any RPCConnectionFactory

    public init(host: String, nfsPort: UInt16? = nil, timeout: Duration = .seconds(20)) {
        self.init(
            host: host,
            credential: .default,
            nfsPortOverride: nfsPort,
            timeout: timeout,
            connectionFactory: NWRPCConnectionFactory()
        )
    }

    init(
        host: String,
        credential: AuthUnixCredential,
        nfsPortOverride: UInt16? = nil,
        timeout: Duration,
        connectionFactory: any RPCConnectionFactory
    ) {
        self.host = host
        self.credential = credential
        self.nfsPortOverride = nfsPortOverride
        self.timeout = timeout
        self.connectionFactory = connectionFactory
    }

    public func mount(exportPath: String) async throws -> NFSMountSession {
        // NFSv3 assigns mountd a dynamic port with no well-known fallback.
        guard let mountPort = try await resolvePort(
            program: NFSProgram.mount,
            version: NFSProgram.mountVersion
        ) else {
            throw NFSError.mountFailed(.notSupported)
        }

        let mounted = try await performMount(exportPath: exportPath, mountPort: mountPort)

        let nfsPort: UInt16
        if let nfsPortOverride {
            nfsPort = nfsPortOverride
        } else {
            nfsPort = try await resolvePort(program: NFSProgram.nfs, version: NFSProgram.nfsVersion)
                ?? NFSWellKnownPort.nfs
        }
        let nfsConnection = try await connectionFactory.connect(host: host, port: nfsPort, timeout: timeout)

        return NFSMountSession(
            host: host,
            exportPath: exportPath,
            mountPort: mountPort,
            nfsPort: nfsPort,
            rootHandle: mounted.handle,
            credential: mounted.credential,
            timeout: timeout,
            connectionFactory: connectionFactory,
            nfsConnection: nfsConnection
        )
    }

    // MARK: - EXPORT (showmount -e)

    public func listExports() async throws -> [String] {
        guard let mountPort = try await resolvePort(
            program: NFSProgram.mount,
            version: NFSProgram.mountVersion
        ) else {
            throw NFSError.mountFailed(.notSupported)
        }
        let connection = try await connectionFactory.connect(host: host, port: mountPort, timeout: timeout)
        defer { Task { await connection.close() } }
        let client = RPCClient(connection: connection)

        // Unlike MNT, EXPORT returns the list directly without a leading mount status.
        var decoder = try await client.call(
            program: NFSProgram.mount,
            version: NFSProgram.mountVersion,
            procedure: MountProcedure.export,
            credential: .none,
            arguments: Data()
        )

        var exports: [String] = []
        var nodeCount = 0
        while try decoder.decodeBool() {
            let dirpath = try decoder.decodeString(maxLength: 4096)
            var groupCount = 0
            while try decoder.decodeBool() {
                _ = try decoder.decodeString(maxLength: 4096)
                groupCount += 1
                if groupCount > 4096 { throw NFSError.malformedResponse }
            }
            let trimmed = dirpath.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { exports.append(trimmed) }
            nodeCount += 1
            if nodeCount > 4096 { throw NFSError.malformedResponse }
        }
        return exports
    }

    // MARK: - portmap

    private func resolvePort(program: UInt32, version: UInt32) async throws -> UInt16? {
        let connection = try await connectionFactory.connect(
            host: host,
            port: NFSWellKnownPort.portmap,
            timeout: timeout
        )
        defer { Task { await connection.close() } }
        let client = RPCClient(connection: connection)

        var encoder = XDREncoder()
        encoder.encode(program)
        encoder.encode(version)
        encoder.encode(PortmapProcedure.protocolTCP)
        encoder.encode(UInt32(0))  // port (ignored for GETPORT)

        var decoder = try await client.call(
            program: NFSProgram.portmap,
            version: NFSProgram.portmapVersion,
            procedure: PortmapProcedure.getPort,
            credential: .none,
            arguments: encoder.data
        )
        let port = try decoder.decodeUInt32()
        guard port > 0, port <= UInt32(UInt16.max) else { return nil }
        return UInt16(port)
    }

    // MARK: - MOUNT

    private func performMount(
        exportPath: String,
        mountPort: UInt16
    ) async throws -> (handle: NFSFileHandle, credential: RPCCredential) {
        let connection = try await connectionFactory.connect(host: host, port: mountPort, timeout: timeout)
        defer { Task { await connection.close() } }
        let client = RPCClient(connection: connection)

        var encoder = XDREncoder()
        encoder.encodeString(exportPath)

        var decoder = try await client.call(
            program: NFSProgram.mount,
            version: NFSProgram.mountVersion,
            procedure: MountProcedure.mnt,
            credential: .unix(credential),
            arguments: encoder.data
        )
        let status = NFSStatus(rawValue: try decoder.decodeUInt32())
        guard status == .ok else {
            throw NFSError.mountFailed(status)
        }
        let handle = try decoder.decodeFileHandle()

        let flavorCount = try decoder.decodeUInt32()
        var flavors: [UInt32] = []
        for _ in 0..<min(flavorCount, 16) {
            flavors.append(try decoder.decodeUInt32())
        }
        let selected: RPCCredential
        if flavors.isEmpty || flavors.contains(RPCConstants.authUnix) {
            selected = .unix(credential)          // the near-universal default
        } else if flavors.contains(RPCConstants.authNone) {
            selected = .none
        } else {
            selected = .unix(credential)          // best effort (e.g. GSS-only lists)
        }
        return (handle, selected)
    }
}
