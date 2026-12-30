import Foundation

enum NFSProcedures {
    static let maxDirectoryEntries = 200_000
    static let maxReadDirIterations = 4_096

    static func getAttributes(
        client: RPCClient,
        credential: RPCCredential,
        handle: NFSFileHandle
    ) async throws -> NFSFileAttributes {
        var encoder = XDREncoder()
        encoder.encodeOpaque(handle.bytes)
        var decoder = try await client.call(
            program: NFSProgram.nfs,
            version: NFSProgram.nfsVersion,
            procedure: NFSProcedure.getAttr,
            credential: credential,
            arguments: encoder.data
        )
        try throwIfNotOK(&decoder)
        return try decoder.decodeFileAttributes()
    }

    static func lookup(
        client: RPCClient,
        credential: RPCCredential,
        directory: NFSFileHandle,
        name: String
    ) async throws -> (handle: NFSFileHandle, attributes: NFSFileAttributes?) {
        var encoder = XDREncoder()
        encoder.encodeOpaque(directory.bytes)
        encoder.encodeString(name)
        var decoder = try await client.call(
            program: NFSProgram.nfs,
            version: NFSProgram.nfsVersion,
            procedure: NFSProcedure.lookup,
            credential: credential,
            arguments: encoder.data
        )
        try throwIfNotOK(&decoder)
        let handle = try decoder.decodeFileHandle()
        let attributes = try decoder.decodePostOpAttributes()
        return (handle, attributes)
    }

    static func read(
        client: RPCClient,
        credential: RPCCredential,
        handle: NFSFileHandle,
        offset: UInt64,
        count: UInt32
    ) async throws -> NFSReadResult {
        var encoder = XDREncoder()
        encoder.encodeOpaque(handle.bytes)
        encoder.encode(offset)
        encoder.encode(count)
        var decoder = try await client.call(
            program: NFSProgram.nfs,
            version: NFSProgram.nfsVersion,
            procedure: NFSProcedure.read,
            credential: credential,
            arguments: encoder.data
        )
        try throwIfNotOK(&decoder)
        _ = try decoder.decodePostOpAttributes()   // file_attributes
        let declaredCount = try decoder.decodeUInt32()
        let eof = try decoder.decodeBool()
        let data = try decoder.decodeOpaque(maxLength: Int(count))
        guard data.count == Int(declaredCount), data.count <= Int(count) else {
            throw NFSError.malformedResponse
        }
        return NFSReadResult(data: data, eof: eof)
    }

    static func readDirectory(
        client: RPCClient,
        credential: RPCCredential,
        directory: NFSFileHandle,
        maxCount: UInt32
    ) async throws -> [NFSDirectoryEntry] {
        var entries: [NFSDirectoryEntry] = []
        var cookie: UInt64 = 0
        var seenCookies: Set<UInt64> = [cookie]
        var cookieVerf = Data(count: 8)
        let dirCount = min(maxCount / 2, 32_768)

        for _ in 0..<maxReadDirIterations {
            var encoder = XDREncoder()
            encoder.encodeOpaque(directory.bytes)
            encoder.encode(cookie)
            encoder.encodeFixedOpaque(cookieVerf)
            encoder.encode(dirCount)
            encoder.encode(maxCount)

            var decoder = try await client.call(
                program: NFSProgram.nfs,
                version: NFSProgram.nfsVersion,
                procedure: NFSProcedure.readDirPlus,
                credential: credential,
                arguments: encoder.data
            )
            try throwIfNotOK(&decoder)
            _ = try decoder.decodePostOpAttributes()          // dir_attributes
            cookieVerf = try decoder.decodeFixedOpaque(8)      // cookieverf3

            var lastCookie: UInt64?
            var follows = try decoder.decodeBool()
            while follows {
                let fileID = try decoder.decodeUInt64()
                let name = try decoder.decodeString(maxLength: 4 * 1024)
                let entryCookie = try decoder.decodeUInt64()
                let attributes = try decoder.decodePostOpAttributes()
                let handle = try decoder.decodePostOpHandle()
                if name != ".", name != ".." {
                    entries.append(
                        NFSDirectoryEntry(
                            name: name,
                            fileID: fileID,
                            handle: handle,
                            attributes: attributes
                        )
                    )
                    guard entries.count <= maxDirectoryEntries else {
                        throw NFSError.malformedResponse
                    }
                }
                lastCookie = entryCookie
                follows = try decoder.decodeBool()
            }
            let eof = try decoder.decodeBool()
            if eof { return entries }
            guard let lastCookie, seenCookies.insert(lastCookie).inserted else {
                throw NFSError.malformedResponse
            }
            cookie = lastCookie
        }
        throw NFSError.malformedResponse
    }

    private static func throwIfNotOK(_ decoder: inout XDRDecoder) throws {
        let status = NFSStatus(rawValue: try decoder.decodeUInt32())
        guard status == .ok else { throw NFSError.status(status) }
    }
}
