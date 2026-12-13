import Foundation

/// Closed-vocabulary evidence for one network-file playback attempt. Never store
/// request URLs, validator values, response bodies, or server error messages.
public struct NetworkFilePlaybackEvidence: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case resolve, read, engine }
    public enum Prefix: String, Codable, Sendable {
        case ebml, isoBaseMedia, html, xml, jsonLike, other

        public init?(bytes: Data) {
            guard bytes.count >= 4 else { return nil }
            if bytes.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { self = .ebml; return }
            if bytes.dropFirst(4).starts(with: "ftyp".utf8) { self = .isoBaseMedia; return }
            let prefix = String(decoding: bytes.prefix(64), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if prefix.hasPrefix("<!doctype html") || prefix.hasPrefix("<html") { self = .html }
            else if prefix.hasPrefix("<?xml") { self = .xml }
            else if prefix.hasPrefix("{") || prefix.hasPrefix("[") { self = .jsonLike }
            else { self = .other }
        }
    }
    public enum Reason: String, Codable, Sendable {
        case invalidInput, unsupportedCapability, unsupportedRange, authentication, trust, permissionDenied
        case protocolViolation, timeout, resourceBusy, sourceChanged, cancelled, transport, prematureEOF, other
        case noVideoStream, noAudioStream, demuxOpen, demuxStreamInfo, demuxRead
    }

    public struct Request: Codable, Equatable, Sendable {
        public enum Operation: String, Codable, Sendable { case propfind, rangeProbe, rangeRead }
        public enum Header: String, Codable, Sendable { case missing, invalid, valid, strong, weak, identity, other }
        public enum Rejection: String, Codable, Sendable {
            case invalidOrigin, crossOriginRedirectRejected, insecureRedirectDowngradeRejected, tooManyRedirects
            case cleartextCredentialRejected, authenticationSchemeNotPermitted, authenticationFailed
            case sessionConfigurationMismatch, trustEvaluationFailed, trustPinMismatch, protocolError
            case malformedMultistatus, responseTooLarge, tooManyEntries, pathEscapesRoot, rangeNotSupported
            case seekableRequiresStrongETag, seekableRequiresValidator, rangeValidationFailed, sourceChanged
            case deliveryConnectionFailed
        }
        public let operation: Operation
        public var start, end: Int64?
        public var anonymous: Bool?
        public var redirects: Int?
        public var status, received: Int?
        public var advertisedLength: Int64?
        public var contentRange, etag, lastModified, encoding: Header?
        public var returnedStart, returnedEnd, returnedTotal: Int64?
        public var rejection: Rejection?
        public var responseFormat: PlaybackFailureDiagnostic.Format?
        public var validatorMatches, sizeMatches, isFile: Bool?
        public var selfEntries: Int?

        public init(_ operation: Operation, start: Int64? = nil, end: Int64? = nil) {
            self.operation = operation
            self.start = start
            self.end = end
        }
    }

    public var stage: Stage
    public var transport: MediaShareTransportKind?
    public var reason: Reason?
    public var transportCode, ffmpegCode: Int32?
    public var fileSize, offset: Int64?
    public var length: Int?
    public var deliveredBytes, prepared: Bool?
    public var prefix: Prefix?
    public var request: Request?

    public init(stage: Stage) { self.stage = stage }

    var supportFields: [String] {
        var fields: [String] = []
        func add<T>(_ key: String, _ value: T?) {
            if let value { fields.append("file_\(key)=\(value)") }
        }
        add("stage", stage.rawValue)
        add("transport", transport?.rawValue)
        add("reason", reason?.rawValue)
        add("transport_code", transportCode)
        add("ffmpeg_code", ffmpegCode)
        add("size", fileSize)
        add("read_offset", offset)
        add("read_length", length)
        add("bytes_reached_player", deliveredBytes)
        add("prefix", prefix?.rawValue)
        add("prepared", prepared)
        if let r = request {
            add("request", r.operation.rawValue)
            add("request_start", r.start)
            add("request_end", r.end)
            add("anonymous_delivery", r.anonymous)
            add("redirects", r.redirects)
            add("http_status", r.status)
            add("received_bytes", r.received)
            add("advertised_bytes", r.advertisedLength)
            add("content_range", r.contentRange?.rawValue)
            add("returned_start", r.returnedStart)
            add("returned_end", r.returnedEnd)
            add("returned_total", r.returnedTotal)
            add("etag", r.etag?.rawValue)
            add("last_modified", r.lastModified?.rawValue)
            add("encoding", r.encoding?.rawValue)
            add("rejection", r.rejection?.rawValue)
            add("response_format", r.responseFormat?.rawValue)
            add("validator_matches", r.validatorMatches)
            add("size_matches", r.sizeMatches)
            add("is_file", r.isFile)
            add("self_entries", r.selfEntries)
        }
        return fields
    }
}

/// One resolver invocation or byte read, never shared across speculative reads,
/// retries, accounts or playback attempts. Delegates may finish on another queue.
public final class NetworkFileRequestCapture: @unchecked Sendable {
    @TaskLocal public static var current: NetworkFileRequestCapture?
    private let lock = NSLock()
    private var request: NetworkFilePlaybackEvidence.Request?
    private var transportKind: MediaShareTransportKind?

    public init() {}
    public var snapshot: NetworkFilePlaybackEvidence.Request? { lock.withLock { request } }
    public var transport: MediaShareTransportKind? {
        get { lock.withLock { transportKind } }
        set { lock.withLock { transportKind = newValue } }
    }
    public func begin(_ value: NetworkFilePlaybackEvidence.Request) { lock.withLock { request = value } }
    public func update(_ body: (inout NetworkFilePlaybackEvidence.Request) -> Void) {
        lock.withLock {
            guard var value = request else { return }
            body(&value)
            request = value
        }
    }
}
