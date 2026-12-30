import Crypto
import Foundation
import Synchronization
import MediaTransportCore
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH

final class NIOSSHSFTPBackend: SFTPTransportBackend, Sendable {
    private struct Connection {
        let group: EventLoopGroup
        let channel: Channel
        let sftpChannel: Channel
        let handler: SFTPClientHandler
        let validator: SFTPHostKeyValidator
    }

    /// `Mutex` is `@unchecked Sendable` unconditionally, and this type's safety
    /// still rests on the hand-audited `@unchecked Sendable` NIO handlers below,
    private struct State {
        var connection: Connection?
        var handshake: Task<Result<Void, Error>, Never>?
        var isConnecting = false
        var lastCapturedHostKeyFingerprint: [UInt8]?
        var isClosed = false
        var nextRequestID: UInt32 = 0
    }

    private let state = Mutex(State())

    private static let connectTimeout: TimeAmount = .seconds(20)
    private static let handshakeTimeout: TimeAmount = .seconds(20)
    private static let operationTimeout: TimeAmount = .seconds(30)

    var capturedHostKeyFingerprint: [UInt8]? {
        state.withLock {
            $0.connection?.validator.capturedFingerprint
                ?? $0.lastCapturedHostKeyFingerprint
        }
    }


    func connect(
        host: String,
        port: Int,
        credential: SFTPMediaTransportCredential,
        hostKeyPolicy: SFTPHostKeyPolicy
    ) async throws {
        // Reserve the slot and publish the handshake in one critical section or shutdown
        // can miss the task it must join.
        let attempt: Task<Result<Void, Error>, Never>? = state.withLock { state in
            guard state.connection == nil, !state.isClosed, !state.isConnecting else {
                return nil
            }
            state.isConnecting = true
            let task = Task<Result<Void, Error>, Never> {
                do {
                    try await self.performConnect(
                        host: host,
                        port: port,
                        credential: credential,
                        hostKeyPolicy: hostKeyPolicy
                    )
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            state.handshake = task
            return task
        }
        guard let attempt else {
            throw MediaTransportError.invalidInput(reason: "SFTP backend already connected")
        }
        let outcome = await withTaskCancellationHandler {
            await attempt.value
        } onCancel: {
            attempt.cancel()
        }
        state.withLock {
            $0.isConnecting = false
            $0.handshake = nil
        }
        try outcome.get()
    }

    private func performConnect(
        host: String,
        port: Int,
        credential: SFTPMediaTransportCredential,
        hostKeyPolicy: SFTPHostKeyPolicy
    ) async throws {

        try Task.checkCancellation()

        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let authDelegate = SFTPUserAuthenticationDelegate(credential: credential)
        let serverAuthDelegate = SFTPHostKeyValidator(policy: hostKeyPolicy)
        // The SSH handshake can stall before the child channel exists, so the deadline must
        // run on the parent pipeline.
        let deadlineHandler = SSHConnectDeadlineHandler(timeout: Self.handshakeTimeout)

        do {
            let bootstrap = ClientBootstrap(group: group)
                .connectTimeout(Self.connectTimeout)
                .channelInitializer { channel in
                    channel.eventLoop.makeCompletedFuture {
                        let handler = NIOSSHHandler(
                            role: .client(
                                .init(
                                    userAuthDelegate: authDelegate,
                                    serverAuthDelegate: serverAuthDelegate
                                )
                            ),
                            allocator: channel.allocator,
                            inboundChildChannelInitializer: nil
                        )
                        let sync = channel.pipeline.syncOperations
                        try sync.addHandler(handler)
                        try sync.addHandler(deadlineHandler)
                    }
                }

            let channel = try await bootstrap.connect(host: host, port: port).get()
            let eventLoop = channel.eventLoop
            let sftpHandler = SFTPClientHandler(eventLoop: eventLoop)

            // (Sendable) event loop and the (@unchecked Sendable) handler inside
            let sftpChannel: Channel
            do {
                sftpChannel = try await channel.pipeline
                    .handler(type: NIOSSHHandler.self)
                    .flatMap { sshHandler -> EventLoopFuture<Channel> in
                        let promise = eventLoop.makePromise(of: Channel.self)
                        sshHandler.createChannel(promise, channelType: .session) { childChannel, channelType in
                            guard channelType == .session else {
                                return childChannel.eventLoop.makeFailedFuture(
                                    MediaTransportError.protocolViolation(reason: "unexpected SSH channel type")
                                )
                            }
                            return childChannel.eventLoop.makeCompletedFuture {
                                try childChannel.syncOptions?.setOption(.allowRemoteHalfClosure, value: true)
                                try childChannel.pipeline.syncOperations.addHandler(sftpHandler)
                            }
                        }
                        return promise.futureResult
                    }.get()
            } catch {
                sftpHandler.failReadyPromise(error: error)
                throw error
            }

            try await sftpHandler.readyFuture.get()
            deadlineHandler.cancel()
            try Task.checkCancellation()

            let wasClosed = state.withLock { state -> Bool in
                if state.isClosed { return true }
                state.connection = Connection(
                    group: group,
                    channel: channel,
                    sftpChannel: sftpChannel,
                    handler: sftpHandler,
                    validator: serverAuthDelegate
                )
                return false
            }
            if wasClosed {
                try? await sftpChannel.close().get()
                try? await channel.close().get()
                try? await group.shutdownGracefully()
                throw MediaTransportError.cancelled
            }
        } catch {
            deadlineHandler.cancel()
            if let fingerprint = serverAuthDelegate.capturedFingerprint {
                state.withLock { $0.lastCapturedHostKeyFingerprint = fingerprint }
            }
            try? await group.shutdownGracefully()
            if error is CancellationError {
                throw MediaTransportError.cancelled
            }
            if authDelegate.didExhaustCredentials {
                throw MediaTransportError.authentication(reason: "SFTP authentication failed")
            }
            throw mapSFTPError(error)
        }
    }

    func realPath(_ path: String) async throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        let body = try await request { id, allocator in
            SFTP.encodeRealPath(id: id, path: path, allocator: allocator)
        }
        switch body {
        case let .name(entries):
            guard let first = entries.first else {
                throw MediaTransportError.protocolViolation(reason: "empty SFTP REALPATH response")
            }
            return first.filename
        case let .status(code, _):
            throw SFTPStatusError(code: code)
        default:
            throw MediaTransportError.protocolViolation(reason: "unexpected SFTP REALPATH response")
        }
    }

    func list(path: String) async throws -> [SFTPBackendEntry] {
        let openBody = try await request { id, allocator in
            SFTP.encodeOpenDir(id: id, path: path, allocator: allocator)
        }
        let handle: ByteBuffer
        switch openBody {
        case let .handle(buffer):
            handle = buffer
        case let .status(code, _):
            throw SFTPStatusError(code: code)
        default:
            throw MediaTransportError.protocolViolation(reason: "unexpected SFTP OPENDIR response")
        }

        do {
            var entries: [SFTPBackendEntry] = []
            loop: while true {
                try Task.checkCancellation()
                let readBody = try await request { id, allocator in
                    SFTP.encodeReadDir(id: id, handle: handle, allocator: allocator)
                }
                switch readBody {
                case let .name(names):
                    for name in names {
                        entries.append(backendEntry(name: name.filename, attributes: name.attributes))
                    }
                case let .status(code, _):
                    if code == .eof { break loop }
                    throw SFTPStatusError(code: code)
                default:
                    throw MediaTransportError.protocolViolation(reason: "unexpected SFTP READDIR response")
                }
            }
            await closeRawHandle(handle)
            return entries
        } catch {
            await closeRawHandle(handle)
            throw error
        }
    }

    func stat(path: String) async throws -> SFTPBackendEntry {
        let body = try await request { id, allocator in
            SFTP.encodeStat(id: id, path: path, allocator: allocator)
        }
        switch body {
        case let .attrs(attributes):
            return backendEntry(name: lastComponent(of: path), attributes: attributes)
        case let .status(code, _):
            throw SFTPStatusError(code: code)
        default:
            throw MediaTransportError.protocolViolation(reason: "unexpected SFTP STAT response")
        }
    }

    func readSmallFile(path: String, maximumBytes: Int) async throws -> Data {
        let opened = try await openFile(path: path)
        do {
            guard opened.entry.kind == .file,
                  let size = opened.entry.size,
                  size <= maximumBytes else {
                throw MediaTransportError.invalidInput(reason: "small-file bound exceeded")
            }
            let data = try await read(handle: opened.handle, offset: 0, length: maximumBytes + 1)
            guard data.count <= maximumBytes else {
                throw MediaTransportError.invalidInput(reason: "small-file bound exceeded")
            }
            await closeFile(handle: opened.handle)
            return data
        } catch {
            await closeFile(handle: opened.handle)
            throw error
        }
    }

    func openFile(path: String) async throws -> (handle: SFTPFileHandle, entry: SFTPBackendEntry) {
        let openBody = try await request { id, allocator in
            SFTP.encodeOpenRead(id: id, path: path, allocator: allocator)
        }
        let rawHandle: ByteBuffer
        switch openBody {
        case let .handle(buffer):
            rawHandle = buffer
        case let .status(code, _):
            throw SFTPStatusError(code: code)
        default:
            throw MediaTransportError.protocolViolation(reason: "unexpected SFTP OPEN response")
        }

        do {
            let attrsBody = try await request { id, allocator in
                SFTP.encodeFStat(id: id, handle: rawHandle, allocator: allocator)
            }
            switch attrsBody {
            case let .attrs(attributes):
                let handle = SFTPFileHandle(rawValue: Array(rawHandle.readableBytesView))
                return (handle, backendEntry(name: lastComponent(of: path), attributes: attributes))
            case let .status(code, _):
                throw SFTPStatusError(code: code)
            default:
                throw MediaTransportError.protocolViolation(reason: "unexpected SFTP FSTAT response")
            }
        } catch {
            await closeRawHandle(rawHandle)
            throw error
        }
    }

    func fstat(handle: SFTPFileHandle) async throws -> SFTPBackendEntry {
        let rawHandle = ByteBuffer(bytes: handle.rawValue)
        let body = try await request { id, allocator in
            SFTP.encodeFStat(id: id, handle: rawHandle, allocator: allocator)
        }
        switch body {
        case let .attrs(attributes):
            return backendEntry(name: "", attributes: attributes)
        case let .status(code, _):
            throw SFTPStatusError(code: code)
        default:
            throw MediaTransportError.protocolViolation(reason: "unexpected SFTP FSTAT response")
        }
    }

    func read(handle: SFTPFileHandle, offset: Int64, length: Int) async throws -> Data {
        guard offset >= 0, length > 0 else {
            throw MediaTransportError.invalidInput(reason: "invalid SFTP read")
        }
        let handleBuffer = ByteBuffer(bytes: handle.rawValue)
        var result = Data()
        result.reserveCapacity(min(length, 8 << 20))
        var position = offset
        var remaining = length

        while remaining > 0 {
            try Task.checkCancellation()
            let chunk = min(remaining, SFTP.maxReadChunk)
            let body = try await request { id, allocator in
                SFTP.encodeRead(
                    id: id,
                    handle: handleBuffer,
                    offset: UInt64(position),
                    length: UInt32(chunk),
                    allocator: allocator
                )
            }
            switch body {
            case let .data(buffer):
                let take = min(buffer.readableBytes, remaining)
                guard take > 0 else { return result }
                result.append(contentsOf: buffer.readableBytesView.prefix(take))
                position += Int64(take)
                remaining -= take
                // SFTP servers can send short DATA packets mid-file, so a short
                // positive read does not imply SSH_FX_EOF.
            case let .status(code, _):
                if code == .eof { return result }
                throw SFTPStatusError(code: code)
            default:
                throw MediaTransportError.protocolViolation(reason: "unexpected SFTP READ response")
            }
        }
        return result
    }

    func closeFile(handle: SFTPFileHandle) async {
        await closeRawHandle(ByteBuffer(bytes: handle.rawValue))
    }

    func shutdown() async {
        let (connection, handshake) = state.withLock { state -> (Connection?, Task<Result<Void, Error>, Never>?) in
            guard !state.isClosed else { return (nil, nil) }
            state.isClosed = true
            defer { state.connection = nil }
            return (state.connection, state.handshake)
        }
        _ = await handshake?.value
        return await finishShutdown(connection)
    }

    private func finishShutdown(_ connection: Connection?) async {
        guard let connection else { return }
        connection.handler.failAll(error: MediaTransportError.cancelled)
        try? await connection.sftpChannel.close().get()
        try? await connection.channel.close().get()
        try? await connection.group.shutdownGracefully()
    }

    // MARK: - Request plumbing

    private func request(
        _ make: @escaping (UInt32, ByteBufferAllocator) -> ByteBuffer
    ) async throws -> SFTP.ResponseBody {
        let connection = try currentConnection()
        let id = nextID()
        let channel = connection.sftpChannel
        let handler = connection.handler
        let eventLoop = channel.eventLoop
        let framed = make(id, channel.allocator)
        let promise = eventLoop.makePromise(of: SFTP.ResponseBody.self)
        let timeout = Self.operationTimeout

        // Register the promise before writing on the same event loop so a fast reply cannot
        // arrive before its request ID is known.
        eventLoop.execute {
            handler.register(id: id, promise: promise)
            let scheduled = eventLoop.scheduleTask(in: timeout) {
                handler.timeoutRequest(id: id)
            }
            promise.futureResult.whenComplete { _ in scheduled.cancel() }
        }
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(framed)))
            .whenFailure { error in
                eventLoop.execute { handler.failRequest(id: id, error: error) }
            }

        // `EventLoopFuture.get()` ignores Swift task cancellation. Fail the pending promise
        // to unblock a cancelled read without waiting for the server.
        return try await withTaskCancellationHandler {
            try await promise.futureResult.get()
        } onCancel: {
            eventLoop.execute { handler.failRequest(id: id, error: CancellationError()) }
        }
    }

    private func closeRawHandle(_ handle: ByteBuffer) async {
        guard let connection = try? currentConnection() else { return }
        let id = nextID()
        let channel = connection.sftpChannel
        let handler = connection.handler
        let eventLoop = channel.eventLoop
        let framed = SFTP.encodeClose(id: id, handle: handle, allocator: channel.allocator)
        let promise = eventLoop.makePromise(of: SFTP.ResponseBody.self)
        let timeout = Self.operationTimeout

        eventLoop.execute {
            handler.register(id: id, promise: promise)
            let scheduled = eventLoop.scheduleTask(in: timeout) {
                handler.timeoutRequest(id: id)
            }
            promise.futureResult.whenComplete { _ in scheduled.cancel() }
        }
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(framed)))
            .whenFailure { error in
                eventLoop.execute { handler.failRequest(id: id, error: error) }
            }
        _ = try? await promise.futureResult.get()
    }

    private func currentConnection() throws -> Connection {
        try state.withLock { state in
            guard !state.isClosed, let connection = state.connection else {
                throw MediaTransportError.cancelled
            }
            return connection
        }
    }

    private func nextID() -> UInt32 {
        state.withLock { state in
            state.nextRequestID &+= 1
            return state.nextRequestID
        }
    }

    private func backendEntry(name: String, attributes: SFTP.FileAttributes) -> SFTPBackendEntry {
        let kind = attributes.kind ?? .file
        return SFTPBackendEntry(
            name: name,
            kind: kind,
            size: kind == .directory ? nil : attributes.size,
            modifiedAt: attributes.modificationTime
        )
    }

    private func lastComponent(of path: String) -> String {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? trimmed
    }
}

// MARK: - SFTP subsystem channel handler

final class SFTPClientHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let eventLoop: EventLoop
    private let readyPromise: EventLoopPromise<Void>
    private var context: ChannelHandlerContext?
    private var inboundBuffer: ByteBuffer
    private var pending: [UInt32: EventLoopPromise<SFTP.ResponseBody>] = [:]
    private var readyResolved = false
    private var sentInit = false
    private var terminalError: Error?

    var readyFuture: EventLoopFuture<Void> { readyPromise.futureResult }

    /// NIO traps on an unfulfilled promise in debug builds. Call this only if the handler never
    /// joins a pipeline; once attached, the pipeline owns completion.
    func failReadyPromise(error: Error) {
        readyPromise.fail(error)
    }

    init(eventLoop: EventLoop) {
        self.eventLoop = eventLoop
        self.readyPromise = eventLoop.makePromise(of: Void.self)
        self.inboundBuffer = ByteBuffer()
    }

    func register(id: UInt32, promise: EventLoopPromise<SFTP.ResponseBody>) {
        if let terminalError {
            promise.fail(terminalError)
            return
        }
        pending[id] = promise
    }

    func failRequest(id: UInt32, error: Error) {
        pending.removeValue(forKey: id)?.fail(error)
    }

    func timeoutRequest(id: UInt32) {
        guard pending[id] != nil else { return }
        failRequest(id: id, error: MediaTransportError.timeout)
        context?.close(promise: nil)
    }

    func failAll(error: Error) {
        if eventLoop.inEventLoop {
            failAll0(error: error)
        } else {
            eventLoop.execute { self.failAll0(error: error) }
        }
    }

    private func failAll0(error: Error) {
        terminalError = terminalError ?? error
        let waiting = pending
        pending.removeAll()
        for promise in waiting.values {
            promise.fail(error)
        }
        if !readyResolved {
            readyResolved = true
            readyPromise.fail(error)
        }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        failAll0(error: MediaTransportError.cancelled)
    }

    func channelActive(context: ChannelHandlerContext) {
        let request = SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true)
        context.triggerUserOutboundEvent(request).whenFailure { [weak self] error in
            self?.failAll0(error: error)
        }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        failAll0(error: MediaTransportError.timeout)
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            sendInit(context: context)
        case is ChannelFailureEvent:
            failAll0(error: MediaTransportError.unsupportedCapability("SFTP subsystem"))
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    private func sendInit(context: ChannelHandlerContext) {
        guard !sentInit else { return }
        sentInit = true
        let packet = SFTP.encodeInit(allocator: context.channel.allocator)
        context.writeAndFlush(wrapOutboundData(packet, context: context)).whenFailure { [weak self] error in
            self?.failAll0(error: error)
        }
    }

    private func wrapOutboundData(_ buffer: ByteBuffer, context: ChannelHandlerContext) -> NIOAny {
        context.channel.eventLoop.preconditionInEventLoop()
        return NIOAny(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard case .byteBuffer(var bytes) = channelData.data else {
            return
        }
        guard channelData.type == .channel else {
            return
        }
        inboundBuffer.writeBuffer(&bytes)
        drainPackets(context: context)
    }

    private func drainPackets(context: ChannelHandlerContext) {
        do {
            while let packet = try SFTP.nextPacket(from: &inboundBuffer) {
                try handlePacket(packet)
            }
            inboundBuffer.discardReadBytes()
        } catch {
            failAll0(error: error)
            context.close(promise: nil)
        }
    }

    private func handlePacket(_ packet: SFTP.RawPacket) throws {
        var payload = packet.payload
        if packet.type == SFTP.PacketType.version.rawValue {
            let version = try SFTP.parseVersion(&payload)
            guard version == SFTP.protocolVersion else {
                if !readyResolved {
                    readyResolved = true
                    readyPromise.fail(MediaTransportError.unsupportedCapability("SFTP protocol version"))
                }
                return
            }
            if !readyResolved {
                readyResolved = true
                readyPromise.succeed(())
            }
            return
        }

        guard let id: UInt32 = payload.readInteger() else {
            throw MediaTransportError.protocolViolation(reason: "SFTP response missing request id")
        }
        let body = try SFTP.parseBody(type: packet.type, payload: &payload)
        guard let promise = pending.removeValue(forKey: id) else {
            return
        }
        promise.succeed(body)
    }
}

// MARK: - Host key validation (the SHA-256 pin)

final class SFTPHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let policy: SFTPHostKeyPolicy
    private let captured = NIOLockedValueBox<[UInt8]?>(nil)

    init(policy: SFTPHostKeyPolicy) {
        self.policy = policy
    }

    var capturedFingerprint: [UInt8]? { captured.withLockedValue { $0 } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        guard let fingerprint = Self.sha256Fingerprint(of: hostKey) else {
            validationCompletePromise.fail(MediaTransportError.trust(reason: "unreadable SFTP host key"))
            return
        }
        captured.withLockedValue { $0 = fingerprint }

        switch policy {
        case let .pinned(expected):
            if constantTimeEqual(fingerprint, expected) {
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(MediaTransportError.trust(reason: "SFTP host key mismatch"))
            }
        case .captureTrustOnFirstUse:
            validationCompletePromise.succeed(())
        }
    }

    static func sha256Fingerprint(of hostKey: NIOSSHPublicKey) -> [UInt8]? {
        let openSSH = String(openSSHPublicKey: hostKey)
        let components = openSSH.split(separator: " ", omittingEmptySubsequences: true)
        guard components.count >= 2, let blob = Data(base64Encoded: String(components[1])) else {
            return nil
        }
        return Array(SHA256.hash(data: blob))
    }
}

final class SFTPUserAuthenticationDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let credential: SFTPMediaTransportCredential
    private let offered = NIOLockedValueBox<Bool>(false)
    private let exhausted = NIOLockedValueBox<Bool>(false)

    var didExhaustCredentials: Bool { exhausted.withLockedValue { $0 } }

    init(credential: SFTPMediaTransportCredential) {
        self.credential = credential
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let alreadyOffered = offered.withLockedValue { value -> Bool in
            defer { value = true }
            return value
        }
        guard !alreadyOffered else {
            exhausted.withLockedValue { $0 = true }
            nextChallengePromise.fail(MediaTransportError.authentication(reason: "SFTP authentication rejected"))
            return
        }

        switch credential {
        case let .password(username, password):
            guard availableMethods.contains(.password) else {
                exhausted.withLockedValue { $0 = true }
                nextChallengePromise.fail(
                    MediaTransportError.authentication(reason: "SFTP server does not accept password auth")
                )
                return
            }
            let offer = NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .password(.init(password: password))
            )
            nextChallengePromise.succeed(offer)
        case .privateKey:
            nextChallengePromise.fail(
                MediaTransportError.unsupportedCapability("SFTP private-key authentication")
            )
        }
    }
}

// MARK: - Helpers

private func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var difference: UInt8 = 0
    for index in lhs.indices {
        difference |= lhs[index] ^ rhs[index]
    }
    return difference == 0
}

final class SSHConnectDeadlineHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private let timeout: TimeAmount
    // Cancellation can arrive off the event loop. Only the boxed loop reference is safe to read
    // there, not the handler context or scheduled task.
    private let loopBox = NIOLockedValueBox<EventLoop?>(nil)
    private var scheduled: Scheduled<Void>?
    private var context: ChannelHandlerContext?
    private var cancelled = false

    init(timeout: TimeAmount) {
        self.timeout = timeout
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        loopBox.withLockedValue { $0 = context.eventLoop }
        arm(context: context)
    }

    func channelActive(context: ChannelHandlerContext) {
        arm(context: context)
        context.fireChannelActive()
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        scheduled?.cancel()
        scheduled = nil
        self.context = nil
    }

    private func arm(context: ChannelHandlerContext) {
        guard scheduled == nil, !cancelled else { return }
        scheduled = context.eventLoop.scheduleTask(in: timeout) { [weak self] in
            self?.context?.close(promise: nil)
        }
    }

    func cancel() {
        guard let loop = loopBox.withLockedValue({ $0 }) else { return }
        loop.execute { [weak self] in
            self?.cancelled = true
            self?.scheduled?.cancel()
            self?.scheduled = nil
        }
    }
}
