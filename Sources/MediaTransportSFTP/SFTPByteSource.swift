import CoreModels
import Foundation
import MediaTransportCore

final class SFTPByteSource: MediaTransportByteSource, @unchecked Sendable {
    let byteSize: Int64

    private let backend: any SFTPTransportBackend
    private let handle: SFTPFileHandle
    private let representation: RemoteFileRepresentation
    private let revalidationInterval: TimeInterval
    private let clock: @Sendable () -> Date
    private let lock = NSLock()
    private var isClosed = false
    private var lastValidatedAt: Date

    init(
        byteSize: Int64,
        backend: any SFTPTransportBackend,
        handle: SFTPFileHandle,
        representation: RemoteFileRepresentation,
        revalidationInterval: TimeInterval,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.byteSize = byteSize
        self.backend = backend
        self.handle = handle
        self.representation = representation
        self.revalidationInterval = max(0, revalidationInterval)
        self.clock = clock
        self.lastValidatedAt = clock()
    }

    func read(at offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length > 0 else {
            throw MediaTransportError.invalidInput(reason: "invalid SFTP byte range")
        }
        let decision: (closed: Bool, revalidate: Bool) = lock.withLock {
            if isClosed { return (true, false) }
            let now = clock()
            if now.timeIntervalSince(lastValidatedAt) >= revalidationInterval {
                lastValidatedAt = now
                return (false, true)
            }
            return (false, false)
        }
        guard !decision.closed else {
            throw MediaTransportError.cancelled
        }
        guard offset < byteSize else {
            return Data()
        }
        let lastByte = byteSize - 1
        let requestedEnd = offset.addingReportingOverflow(Int64(length) - 1)
        let end = requestedEnd.overflow ? lastByte : min(requestedEnd.partialValue, lastByte)
        let clampedLength = Int(end - offset + 1)

        do {
            if decision.revalidate {
                let current = try await backend.fstat(handle: handle)
                try validateSFTPRepresentation(current, against: representation)
            }
            return try await backend.read(handle: handle, offset: offset, length: clampedLength)
        } catch {
            throw mapSFTPError(error)
        }
    }

    func shutdown() async {
        let shouldClose = lock.withLock {
            guard !isClosed else { return false }
            isClosed = true
            return true
        }
        guard shouldClose else { return }
        await backend.closeFile(handle: handle)
    }
}
