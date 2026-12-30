import CoreModels
import Foundation

public enum HTTPHeaderUtilities {
    public static func normalizedHeaders(from allHeaderFields: [AnyHashable: Any]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in allHeaderFields {
            guard let keyString = key as? String else { continue }
            result[keyString.lowercased()] = "\(value)"
        }
        return result
    }

    public static func normalizedHeaders(from headers: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in headers {
            result[key.lowercased()] = value
        }
        return result
    }
}

struct ContentRange: Equatable {
    let start: Int64
    let end: Int64
    let total: Int64

    static func parse(_ value: String) -> ContentRange? {
        let unitAndRange = value.split(
            maxSplits: 1,
            omittingEmptySubsequences: true,
            whereSeparator: \.isWhitespace
        )
        guard unitAndRange.count == 2,
              unitAndRange[0].lowercased() == "bytes" else {
            return nil
        }
        let remainder = unitAndRange[1]
        let parts = remainder.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] != "*", let total = Int64(parts[1]) else { return nil }

        let rangeParts = parts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard rangeParts.count == 2, let start = Int64(rangeParts[0]), let end = Int64(rangeParts[1]) else {
            return nil
        }
        guard start >= 0, end >= start, end < total, total > 0 else { return nil }
        return ContentRange(start: start, end: end, total: total)
    }
}

public enum RangeValidator: Equatable, Sendable {
    case strongETag(ETag)
    case lastModified(Date)
    /// Range and size checks cannot detect same-size edits without a validator. Never reuse
    /// these bytes on disk.
    case unvalidatedPlayback
}

public struct RangeProbeResult: Equatable, Sendable {
    public let validator: RangeValidator
    public let totalLength: Int64
    public let resourceURL: URL
    public let lastModified: Date?
    public let initialData: Data
    public let usesAnonymousSession: Bool

    public var etag: ETag? {
        guard case .strongETag(let etag) = validator else { return nil }
        return etag
    }

    public init(etag: ETag, totalLength: Int64, resourceURL: URL) {
        self.init(validator: .strongETag(etag), totalLength: totalLength, resourceURL: resourceURL)
    }

    init(
        validator: RangeValidator,
        totalLength: Int64,
        resourceURL: URL,
        lastModified: Date? = nil,
        usesAnonymousSession: Bool = false,
        initialData: Data = Data()
    ) {
        self.validator = validator
        self.totalLength = totalLength
        self.resourceURL = resourceURL
        if case .lastModified(let date) = validator {
            self.lastModified = date
        } else {
            self.lastModified = lastModified
        }
        self.usesAnonymousSession = usesAnonymousSession
        self.initialData = initialData
    }
}

public enum RangeProbe {
    /// Raw headers can expose credentials, identifiers or signed delivery URLs. Report only
    /// classifications and byte counts.
    static func diagnosticSummary(status: Int, headers: [String: String], bodyLength: Int) -> String {
        var request = NetworkFilePlaybackEvidence.Request(.rangeRead)
        recordHeaders(headers, in: &request)
        return "status=\(status) bytes=\(bodyLength) etag=\(request.etag?.rawValue ?? "missing") "
            + "lastModified=\(request.lastModified?.rawValue ?? "missing") contentRange=\(request.contentRange?.rawValue ?? "missing") "
            + "encoding=\(request.encoding?.rawValue ?? "missing")"
    }

    static func recordHeaders(_ headers: [String: String], in request: inout NetworkFilePlaybackEvidence.Request) {
        let normalized = HTTPHeaderUtilities.normalizedHeaders(from: headers)
        if let raw = normalized["etag"] {
            if let parsed = ETag(headerValue: raw) {
                request.etag = parsed.isWeak ? .weak : .strong
            } else {
                request.etag = .invalid
            }
        } else {
            request.etag = .missing
        }
        request.lastModified = normalized["last-modified"].map {
            HTTPDate.parse($0) == nil ? .invalid : .valid
        } ?? .missing
        if let range = normalized["content-range"].flatMap(ContentRange.parse) {
            request.contentRange = .valid
            request.returnedStart = range.start
            request.returnedEnd = range.end
            request.returnedTotal = range.total
        } else {
            request.contentRange = normalized["content-range"] == nil ? .missing : .invalid
        }
        request.encoding = normalized["content-encoding"].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "identity"
                ? .identity : .other
        } ?? .missing
    }

    // MARK: - Probe (establishes seekability)

    static let probeByteCount = 2
    public static let initialReadByteCount = 256 * 1024

    public static func probeRequest(url: URL, prefetch: Bool = false) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let length = prefetch ? initialReadByteCount : probeByteCount
        request.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return request
    }

    public static func validateProbe(
        status: Int,
        headers: [String: String],
        bodyLength: Int,
        resourceURL: URL,
        prefetch: Bool = false,
        allowUnvalidatedPlayback: Bool = false
    ) -> Result<RangeProbeResult, TransportError> {
        if status == 412 {
            return .failure(.sourceChanged(reason: "412 Precondition Failed during range probe"))
        }
        if status == 200 {
            return .failure(.rangeNotSupported(reason: "server returned 200 OK — ignored the Range request, not seekable"))
        }
        guard status == 206 else {
            return .failure(.rangeNotSupported(reason: "expected 206 Partial Content for probe, got \(status)"))
        }

        let normalized = HTTPHeaderUtilities.normalizedHeaders(from: headers)
        if let contentEncoding = normalized["content-encoding"],
           contentEncoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "identity" {
            return .failure(.rangeValidationFailed(reason: "range response used a content encoding"))
        }
        let lastModified = normalized["last-modified"].flatMap(HTTPDate.parse)
        let validator: RangeValidator
        if let raw = normalized["etag"], let etag = ETag(headerValue: raw), etag.isValidStrongValidator {
            validator = .strongETag(etag)
        } else if let date = lastModified {
            validator = .lastModified(date)
        } else if allowUnvalidatedPlayback,
                  normalized["etag"] == nil, normalized["last-modified"] == nil {
            validator = .unvalidatedPlayback
        } else {
            return .failure(.seekableRequiresValidator)
        }
        guard let contentRangeHeader = normalized["content-range"], let contentRange = ContentRange.parse(contentRangeHeader) else {
            return .failure(.rangeValidationFailed(reason: "missing/malformed Content-Range on probe"))
        }
        let expectedLength = Int(min(Int64(prefetch ? initialReadByteCount : probeByteCount), contentRange.total))
        guard contentRange.start == 0, contentRange.end == Int64(expectedLength - 1) else {
            return .failure(.rangeValidationFailed(reason: "probe Content-Range did not match the requested prefix"))
        }
        guard bodyLength == expectedLength else {
            return .failure(.rangeValidationFailed(reason: "probe body length \(bodyLength) != \(expectedLength)"))
        }
        return .success(
            RangeProbeResult(
                validator: validator,
                totalLength: contentRange.total,
                resourceURL: resourceURL,
                lastModified: lastModified
            )
        )
    }

    // MARK: - Bounded reads

    public static let defaultMaxReadBytes: Int64 = 64 * 1024 * 1024

    public static func readRequest(
        url: URL,
        start: Int64,
        end: Int64,
        ifMatch etag: ETag,
        maxReadBytes: Int64 = defaultMaxReadBytes
    ) -> Result<URLRequest, TransportError> {
        readRequest(url: url, start: start, end: end, validator: .strongETag(etag), maxReadBytes: maxReadBytes)
    }

    public static func readRequest(
        url: URL,
        start: Int64,
        end: Int64,
        validator: RangeValidator,
        maxReadBytes: Int64 = defaultMaxReadBytes
    ) -> Result<URLRequest, TransportError> {
        guard start >= 0, end >= start else {
            return .failure(.rangeValidationFailed(reason: "invalid range \(start)-\(end)"))
        }
        let (sizeMinusOne, subtractOverflowed) = end.subtractingReportingOverflow(start)
        if subtractOverflowed {
            return .failure(.rangeValidationFailed(reason: "range size arithmetic overflowed"))
        }
        let (size, addOverflowed) = sizeMinusOne.addingReportingOverflow(1)
        if addOverflowed {
            return .failure(.rangeValidationFailed(reason: "range size arithmetic overflowed"))
        }
        guard size <= maxReadBytes else {
            return .failure(.rangeValidationFailed(reason: "requested range size \(size) exceeds max \(maxReadBytes)"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        switch validator {
        case .strongETag(let etag):
            guard etag.isValidStrongValidator else {
                return .failure(.seekableRequiresStrongETag)
            }
            request.setValue(etag.rawValue, forHTTPHeaderField: "If-Match")
        case .lastModified(let date):
            guard date.timeIntervalSince1970.isFinite else {
                return .failure(.seekableRequiresValidator)
            }
            request.setValue(HTTPDate.string(from: date), forHTTPHeaderField: "If-Unmodified-Since")
        case .unvalidatedPlayback:
            break
        }
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return .success(request)
    }

    public static func validateRead(
        status: Int,
        headers: [String: String],
        bodyLength: Int,
        expectedStart: Int64,
        expectedEnd: Int64,
        expectedTotal: Int64,
        expectedETag: ETag
    ) -> Result<Void, TransportError> {
        validateRead(
            status: status, headers: headers, bodyLength: bodyLength,
            expectedStart: expectedStart, expectedEnd: expectedEnd, expectedTotal: expectedTotal,
            expectedValidator: .strongETag(expectedETag)
        )
    }

    public static func validateRead(
        status: Int,
        headers: [String: String],
        bodyLength: Int,
        expectedStart: Int64,
        expectedEnd: Int64,
        expectedTotal: Int64,
        expectedValidator: RangeValidator
    ) -> Result<Void, TransportError> {
        if status == 412 {
            return .failure(.sourceChanged(reason: "412 Precondition Failed — resource changed since it was probed"))
        }
        if status == 200 {
            return .failure(.rangeValidationFailed(reason: "server returned 200 OK instead of 206 Partial Content for a ranged read"))
        }
        guard status == 206 else {
            return .failure(.rangeValidationFailed(reason: "expected 206 Partial Content, got \(status)"))
        }

        let normalized = HTTPHeaderUtilities.normalizedHeaders(from: headers)
        if let contentEncoding = normalized["content-encoding"],
           contentEncoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "identity" {
            return .failure(.rangeValidationFailed(reason: "range response used a content encoding"))
        }
        switch expectedValidator {
        case .strongETag(let expectedETag):
            guard expectedETag.isValidStrongValidator else {
                return .failure(.seekableRequiresStrongETag)
            }
            guard let raw = normalized["etag"], let etag = ETag(headerValue: raw),
                  etag.isValidStrongValidator, etag == expectedETag else {
                return .failure(.sourceChanged(reason: "ETag missing or changed since the resource was probed"))
            }
        case .lastModified(let expectedDate):
            guard let raw = normalized["last-modified"], HTTPDate.parse(raw) == expectedDate else {
                return .failure(.sourceChanged(reason: "Last-Modified missing or changed since the resource was probed"))
            }
        case .unvalidatedPlayback:
            break
        }
        guard let contentRangeHeader = normalized["content-range"], let contentRange = ContentRange.parse(contentRangeHeader) else {
            return .failure(.rangeValidationFailed(reason: "missing/malformed Content-Range on bounded read"))
        }
        guard contentRange.start == expectedStart, contentRange.end == expectedEnd, contentRange.total == expectedTotal else {
            return .failure(
                .rangeValidationFailed(
                    reason: "Content-Range bytes \(contentRange.start)-\(contentRange.end)/\(contentRange.total) " +
                        "did not match requested bytes=\(expectedStart)-\(expectedEnd)/\(expectedTotal)"
                )
            )
        }
        guard expectedStart >= 0, expectedEnd >= expectedStart else {
            return .failure(.rangeValidationFailed(reason: "invalid expected range"))
        }
        let (sizeMinusOne, subtractOverflowed) = expectedEnd.subtractingReportingOverflow(expectedStart)
        let (expectedBodyLength, addOverflowed) = sizeMinusOne.addingReportingOverflow(1)
        guard !subtractOverflowed, !addOverflowed else {
            return .failure(.rangeValidationFailed(reason: "expected range size arithmetic overflowed"))
        }
        guard Int64(bodyLength) == expectedBodyLength else {
            return .failure(.rangeValidationFailed(reason: "body length \(bodyLength) != expected \(expectedBodyLength)"))
        }
        return .success(())
    }
}
