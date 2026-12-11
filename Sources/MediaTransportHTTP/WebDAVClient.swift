import CoreModels
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Orchestrates the WebDAV/HTTP requests this module proves out — capability
/// probing, bounded directory listing, and validated ranged reads — always
/// through a ``TransportSessionRegistry``-managed ephemeral session, and
/// always preflighted through ``CredentialPreflight`` before a request is
/// built.
///
/// Used by the WebDAV media transport for browsing and file delivery.
public struct WebDAVClient: Sendable {
    private let registry: TransportSessionRegistry

    public init(registry: TransportSessionRegistry) {
        self.registry = registry
    }

    /// Proves that the configured root is a WebDAV collection, rather than
    /// relying on OPTIONS headers that proxies may omit or block.
    public func validateCollection(
        root: WebDAVRoot,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy
    ) async throws {
        let response = try await propfind(
            root: root, path: root.path, depth: .zero, sessionKey: sessionKey,
            credential: credential, trustPolicy: trustPolicy, limits: .default
        )
        try PropfindXMLParser.validateCollection(data: response.data, root: root, requestPath: response.path)
    }

    /// `OPTIONS` capability probe. Returns the normalized (lower-cased-key)
    /// response headers so a caller can inspect `DAV`/`Allow` without this
    /// module hard-coding an opinion about what capabilities matter.
    public func capabilities(
        url: URL,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy
    ) async throws -> [String: String] {
        let (_, response) = try await execute(
            requestBuilder: { WebDAVRequestBuilder.options(url: $0) },
            url: url,
            sessionKey: sessionKey,
            credential: credential,
            trustPolicy: trustPolicy,
            maxResponseBytes: 64 * 1024
        )
        try validateAuthenticationStatus(response)
        guard (200..<300).contains(response.statusCode) else {
            throw TransportError.protocolError(
                status: response.statusCode,
                detail: "expected a successful OPTIONS response"
            )
        }
        return HTTPHeaderUtilities.normalizedHeaders(from: response.allHeaderFields)
    }

    /// Bounded `PROPFIND` + parse. `path` is the already-normalized,
    /// root-relative path being listed (must be at/under `root.path`).
    public func listChildren(
        root: WebDAVRoot,
        path: String,
        depth: PropfindDepth,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        limits: PropfindParseLimits = .default
    ) async throws -> [WebDAVEntry] {
        let response = try await propfind(
            root: root, path: path, depth: depth, sessionKey: sessionKey,
            credential: credential, trustPolicy: trustPolicy, limits: limits
        )
        return try PropfindXMLParser.parse(data: response.data, root: root, requestPath: response.path, limits: limits)
    }

    private func propfind(
        root: WebDAVRoot, path: String, depth: PropfindDepth, sessionKey: TransportSessionKey,
        credential: WebDAVCredential, trustPolicy: TrustPolicy, limits: PropfindParseLimits
    ) async throws -> (data: Data, path: String) {
        NetworkFileRequestCapture.current?.begin(.init(.propfind))
        guard WebDAVPathPolicy.isNormalizedDecodedPath(path),
              WebDAVPathPolicy.isWithinRoot(path, root: root.path) else {
            throw TransportError.pathEscapesRoot
        }
        guard let url = root.origin.url(path: path) else {
            throw TransportError.invalidOrigin(reason: "could not build URL for path \(path)")
        }

        let (data, response) = try await execute(
            requestBuilder: { WebDAVRequestBuilder.propfind(url: $0, depth: depth) },
            url: url,
            sessionKey: sessionKey,
            credential: credential,
            trustPolicy: trustPolicy,
            maxResponseBytes: limits.maxResponseBytes
        )
        if depth == .zero || sessionKey.role != .scanner || response.statusCode != 207 {
            HandoffDiagnostics.emit(
                "webdav PROPFIND depth=\(depth == .zero ? 0 : 1) role=\(sessionKey.role.rawValue)"
                    + " resource=\(HandoffDiagnostics.correlationID(path)) status=\(response.statusCode) bytes=\(data.count)"
            )
        }
        try validateAuthenticationStatus(response)
        guard response.statusCode == 207 else {
            throw TransportError.protocolError(status: response.statusCode, detail: "expected 207 Multi-Status from PROPFIND")
        }
        guard let finalURL = response.url,
              TransportOrigin(url: finalURL) == root.origin,
              let finalPath = WebDAVPathPolicy.normalizedPath(of: finalURL),
              WebDAVPathPolicy.isWithinRoot(finalPath, root: root.path) else {
            throw TransportError.pathEscapesRoot
        }
        return (data, finalPath)
    }

    /// Establishes a GET validator and size with a bounded probe, optionally
    /// retaining the first playback window instead of discarding two bytes.
    /// Same-origin hops remain root-bound; external HTTPS media hops use an
    /// isolated anonymous session. Its final URL lives only in the source lease.
    /// Opt-in delivery connection failures let the owner revalidate DAV identity
    /// before a bounded fresh opening; this client never retries the request.
    public func probeRange(
        root: WebDAVRoot,
        url: URL,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        prefetch: Bool = false,
        reportDeliveryConnectionFailure: Bool = false,
        allowUnvalidatedPlayback: Bool = false
    ) async throws -> RangeProbeResult {
        let (result, anonymous) = try await executeMediaGET(
            requestBuilder: { RangeProbe.probeRequest(url: $0, prefetch: prefetch) },
            root: root,
            url: url,
            sessionKey: sessionKey,
            credential: credential,
            trustPolicy: trustPolicy,
            maxResponseBytes: prefetch ? RangeProbe.initialReadByteCount : RangeProbe.probeByteCount,
            reportDeliveryConnectionFailure: reportDeliveryConnectionFailure
        )
        let (data, response) = (result.data, result.response)
        try validateAuthenticationStatus(response)
        // Surface a transient/error status as a classifiable protocol error
        // *before* range validation, which would otherwise mislabel a 500/503/
        // 408 as a terminal "range unsupported". 412 (precondition) is left for
        // RangeProbe to interpret as a source change.
        guard response.statusCode < 400 || response.statusCode == 412 else {
            throw TransportError.protocolError(status: response.statusCode, detail: "unexpected status during range probe")
        }
        guard let resourceURL = response.url else {
            throw TransportError.invalidOrigin(reason: "range probe response had no URL")
        }
        let headers = HTTPHeaderUtilities.normalizedHeaders(from: response.allHeaderFields)
        switch RangeProbe.validateProbe(
            status: response.statusCode,
            headers: headers,
            bodyLength: data.count,
            resourceURL: resourceURL,
            prefetch: prefetch,
            allowUnvalidatedPlayback: allowUnvalidatedPlayback && anonymous
                && sessionKey.role == .playback && TransportOrigin(url: resourceURL) != root.origin
        ) {
        case .success(let result):
            return RangeProbeResult(
                validator: result.validator,
                totalLength: result.totalLength,
                resourceURL: result.resourceURL,
                lastModified: result.lastModified,
                usesAnonymousSession: anonymous,
                initialData: prefetch ? data : Data()
            )
        case .failure(let error):
            HandoffDiagnostics.emit(
                "webdav PROBE_REJECTED failure=\(error) anonymous=\(anonymous) prefetch=\(prefetch) "
                    + RangeProbe.diagnosticSummary(
                        status: response.statusCode, headers: headers, bodyLength: data.count
                    )
            )
            throw error
        }
    }

    /// A single bounded read gated on the validator `probeRange` returned.
    /// Never rebinds an active source to a new delivery URL/representation.
    /// Throws ``TransportError/sourceChanged(reason:)``
    /// if the resource changed since the probe.
    public func readRange(
        url: URL,
        start: Int64,
        end: Int64,
        representation: RangeProbeResult,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        maxReadBytes: Int64 = RangeProbe.defaultMaxReadBytes
    ) async throws -> Data {
        NetworkFileRequestCapture.current?.begin(.init(.rangeRead, start: start, end: end))
        NetworkFileRequestCapture.current?.update { $0.anonymous = representation.usesAnonymousSession }
        if representation.validator == .unvalidatedPlayback {
            guard representation.usesAnonymousSession, sessionKey.role == .playback else {
                throw TransportError.seekableRequiresValidator
            }
        }
        let builtRequest: URLRequest
        guard url.absoluteString == representation.resourceURL.absoluteString else {
            throw TransportError.sourceChanged(reason: "read URL did not match the probed resource")
        }
        switch RangeProbe.readRequest(
            url: url,
            start: start,
            end: end,
            validator: representation.validator,
            maxReadBytes: maxReadBytes
        ) {
        case .success(let request):
            builtRequest = request
        case .failure(let error):
            throw error
        }

        let (readSizeMinusOne, subtractOverflowed) = end.subtractingReportingOverflow(start)
        let (readSize, addOverflowed) = readSizeMinusOne.addingReportingOverflow(1)
        guard !subtractOverflowed,
              !addOverflowed,
              readSize <= Int64(Int.max) else {
            throw TransportError.rangeValidationFailed(reason: "range size cannot be represented")
        }

        let data: Data
        let response: HTTPURLResponse
        if representation.usesAnonymousSession {
            let result = try await executeAnonymousMediaGET(
                request: builtRequest, sourceKey: sessionKey, maxResponseBytes: Int(readSize)
            )
            (data, response) = (result.data, result.response)
        } else {
            (data, response) = try await execute(
                requestBuilder: { _ in builtRequest },
                url: url,
                sessionKey: sessionKey,
                credential: credential,
                trustPolicy: trustPolicy,
                maxResponseBytes: Int(readSize),
                followRedirects: false
            )
        }
        try validateAuthenticationStatus(response)
        // A transient/error status (500/503/408/504/…) must be classifiable as
        // such, not funneled through range validation into a terminal
        // `.rangeValidationFailed`. 412 (If-Match precondition failed) is left
        // for RangeProbe to map to `.sourceChanged`.
        guard response.statusCode < 400 || response.statusCode == 412 else {
            throw TransportError.protocolError(status: response.statusCode, detail: "unexpected status during ranged read")
        }
        guard response.url?.absoluteString == representation.resourceURL.absoluteString else {
            throw TransportError.sourceChanged(reason: "read response URL did not match the probed resource")
        }
        guard !(300..<400).contains(response.statusCode) else {
            throw TransportError.sourceChanged(reason: "active media representation redirected")
        }
        let headers = HTTPHeaderUtilities.normalizedHeaders(from: response.allHeaderFields)
        switch RangeProbe.validateRead(
            status: response.statusCode,
            headers: headers,
            bodyLength: data.count,
            expectedStart: start,
            expectedEnd: end,
            expectedTotal: representation.totalLength,
            expectedValidator: representation.validator
        ) {
        case .success:
            return data
        case .failure(let error):
            NetworkFileRequestCapture.current?.update {
                RangeProbe.recordHeaders(headers, in: &$0)
                switch representation.validator {
                case .strongETag(let expected): $0.validatorMatches = headers["etag"].flatMap(ETag.init(headerValue:)) == expected
                case .lastModified(let expected): $0.validatorMatches = headers["last-modified"].flatMap(HTTPDate.parse) == expected
                case .unvalidatedPlayback: break
                }
            }
            HandoffDiagnostics.emit(
                "webdav READ_REJECTED failure=\(error) anonymous=\(representation.usesAnonymousSession) "
                    + RangeProbe.diagnosticSummary(
                        status: response.statusCode, headers: headers, bodyLength: data.count
                    )
            )
            throw error
        }
    }

    /// Verifies independent access to the exact already-probed representation,
    /// including same-origin delivery grants. No account session, cookies,
    /// credentials, redirects or trust overrides participate in this read.
    public func validateAnonymousAccess(
        to representation: RangeProbeResult, sessionKey: TransportSessionKey
    ) async throws {
        let anonymous = RangeProbeResult(
            validator: representation.validator,
            totalLength: representation.totalLength,
            resourceURL: representation.resourceURL,
            lastModified: representation.lastModified,
            usesAnonymousSession: true
        )
        _ = try await readRange(
            url: anonymous.resourceURL, start: 0, end: 1, representation: anonymous,
            sessionKey: sessionKey, credential: .anonymous, trustPolicy: .system, maxReadBytes: 2
        )
    }

    /// Bounded `PROPFIND` `Depth: 0` + parse for a **single** resource
    /// (`stat`). Unlike ``listChildren(root:path:depth:…)`` this keeps the
    /// self-entry (a Depth:0 response's only entry) and returns exactly it,
    /// failing closed if the server returns no usable entry or more than one.
    public func properties(
        root: WebDAVRoot,
        path: String,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        limits: PropfindParseLimits = .default
    ) async throws -> WebDAVEntry {
        let (data, finalPath) = try await propfind(
            root: root, path: path, depth: .zero, sessionKey: sessionKey,
            credential: credential, trustPolicy: trustPolicy, limits: limits
        )
        let entries = try PropfindXMLParser.parse(
            data: data,
            root: root,
            requestPath: finalPath,
            limits: limits,
            includeSelfEntry: true
        )
        // A Depth:0 PROPFIND describes exactly the queried resource. Select the
        // self-entry explicitly rather than trusting the server returned only
        // it — a misbehaving server that echoes a sibling/child (or several)
        // must not cause us to return the wrong resource's metadata.
        let selfEntries = entries.filter {
            WebDAVPathPolicy.isSelfEntry(resolvedPath: $0.resolvedPath, requestPath: finalPath)
        }
        guard selfEntries.count == 1, let entry = selfEntries.first else {
            NetworkFileRequestCapture.current?.update { $0.selfEntries = selfEntries.count }
            HandoffDiagnostics.emit(
                "webdav STAT_REJECTED check=self-entry entries=\(entries.count) matches=\(selfEntries.count)"
            )
            if let first = selfEntries.first, selfEntries.count > 1 {
                let others = selfEntries.dropFirst()
                HandoffDiagnostics.emit(
                    "webdav STAT_CONFLICT"
                        + " pathEqual=\(others.allSatisfy { $0.resolvedPath == first.resolvedPath })"
                        + " kindEqual=\(others.allSatisfy { $0.isCollection == first.isCollection })"
                        + " sizeEqual=\(others.allSatisfy { $0.contentLength == first.contentLength })"
                        + " etagEqual=\(others.allSatisfy { $0.etag == first.etag })"
                        + " strongETag=\(selfEntries.allSatisfy { $0.etag?.isValidStrongValidator == true })"
                        + " modifiedEqual=\(others.allSatisfy { $0.lastModified == first.lastModified })"
                        + " typeEqual=\(others.allSatisfy { $0.contentType == first.contentType })"
                )
            }
            throw TransportError.malformedMultistatus(
                reason: "Depth:0 PROPFIND did not return exactly the queried resource (\(selfEntries.count) self-entries)"
            )
        }
        return entry
    }

    /// A single unconditional bounded whole-file `GET`, capped at `maxBytes`.
    /// A body that exceeds the cap is a hard ``TransportError/responseTooLarge``
    /// (never a silent truncation), so a caller can't mistake a partial read of
    /// a large file for a complete small one. Intended for small sidecar/
    /// metadata files, not media byte-ranges (use ``readRange`` for those).
    public func getBounded(
        root: WebDAVRoot,
        url: URL,
        maxBytes: Int,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy
    ) async throws -> Data {
        guard maxBytes > 0 else {
            throw TransportError.rangeValidationFailed(reason: "bounded read cap must be positive")
        }
        let (result, _) = try await executeMediaGET(
            requestBuilder: { WebDAVRequestBuilder.get(url: $0) },
            root: root,
            url: url,
            sessionKey: sessionKey,
            credential: credential,
            trustPolicy: trustPolicy,
            maxResponseBytes: maxBytes
        )
        let (data, response) = (result.data, result.response)
        try validateAuthenticationStatus(response)
        guard response.statusCode == 200 else {
            throw TransportError.protocolError(
                status: response.statusCode,
                detail: "expected 200 OK for a bounded whole-file GET"
            )
        }
        return data
    }

    // MARK: - Shared execution path

    /// Downloads a validator-free delivery grant as one response, never ranges.
    /// The caller discards every incomplete attempt instead of reusing its bytes.
    public func streamWholeDelivery(
        representation: RangeProbeResult,
        sessionKey: TransportSessionKey,
        consume: @escaping @Sendable (Data) async throws -> Void
    ) async throws {
        guard representation.validator == .unvalidatedPlayback,
              representation.usesAnonymousSession, sessionKey.role == .playback,
              let origin = TransportOrigin(url: representation.resourceURL), origin.isSecure,
              origin != sessionKey.origin,
              representation.totalLength > 0, representation.totalLength <= Int64(Int.max) else {
            throw TransportError.seekableRequiresValidator
        }
        let expected = representation.totalLength
        let url = representation.resourceURL
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let session = try await registry.mediaSession(for: sessionKey, origin: origin)
        let stream = TransportResponseStream(consume: consume)
        try await withTaskCancellationHandler {
            do {
                let result = try await session.data(
                    for: request, maxResponseBytes: Int(expected), followRedirects: false, stream: stream
                ) { response in
                    guard response.url?.absoluteString == url.absoluteString else {
                        throw TransportError.sourceChanged(reason: "whole response URL changed")
                    }
                    guard response.statusCode == 200 else {
                        throw TransportError.protocolError(status: response.statusCode, detail: "expected a whole-file response")
                    }
                    if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"),
                       encoding.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "identity" {
                        throw TransportError.rangeValidationFailed(reason: "whole response used content encoding")
                    }
                    if response.expectedContentLength >= 0, response.expectedContentLength != expected {
                        throw TransportError.sourceChanged(reason: "whole response size changed")
                    }
                    guard response.value(forHTTPHeaderField: "Content-Range") == nil else {
                        throw TransportError.rangeValidationFailed(reason: "unexpected partial response")
                    }
                }
                guard result.response.statusCode == 200 else {
                    throw TransportError.protocolError(status: result.response.statusCode, detail: "whole response refused")
                }
                try await stream.finish(expectedBytes: expected)
                try Task.checkCancellation()
            } catch {
                stream.cancel()
                // Join admitted writes before the caller discards its partial file.
                // Preserve consumer failures (e.g. disk full) over URL cancellation.
                do { try await stream.finish() } catch is CancellationError {
                } catch {
                    throw error
                }
                throw error
            }
        } onCancel: {
            stream.cancel()
        }
    }

    private func executeMediaGET(
        requestBuilder: (URL) -> URLRequest,
        root: WebDAVRoot,
        url: URL,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        maxResponseBytes: Int,
        reportDeliveryConnectionFailure: Bool = false
    ) async throws -> (TransportDataResponse, Bool) {
        guard sessionKey.origin == root.origin else {
            throw TransportError.invalidOrigin(reason: "media root did not match session")
        }
        try WebDAVMediaRedirectPolicy.validateRootURL(url, root: root)
        var currentURL = url
        var anonymous = false
        for hop in 0...WebDAVMediaRedirectPolicy.maximumRedirects {
            try Task.checkCancellation()
            if let capture = NetworkFileRequestCapture.current {
                var request = NetworkFilePlaybackEvidence.Request(.rangeProbe, start: 0, end: Int64(maxResponseBytes - 1))
                request.redirects = hop
                request.anonymous = anonymous
                capture.begin(request)
            }
            let result: TransportDataResponse
            if anonymous {
                do {
                    result = try await executeAnonymousMediaGET(
                        request: requestBuilder(currentURL), sourceKey: sessionKey, maxResponseBytes: maxResponseBytes
                    )
                } catch TransportError.transport(let code)
                    where reportDeliveryConnectionFailure && code == URLError.cannotConnectToHost.rawValue {
                    throw TransportError.deliveryConnectionFailed
                }
            } else {
                let (data, response) = try await execute(
                    requestBuilder: requestBuilder, url: currentURL, sessionKey: sessionKey,
                    credential: credential, trustPolicy: trustPolicy,
                    maxResponseBytes: maxResponseBytes, followRedirects: false
                )
                result = TransportDataResponse(data: data, response: response)
            }
            guard result.response.url?.absoluteString == currentURL.absoluteString else {
                throw TransportError.invalidOrigin(reason: "media response did not match requested URL")
            }
            guard WebDAVMediaRedirectPolicy.statuses.contains(result.response.statusCode) else {
                return (result, anonymous)
            }
            guard hop < WebDAVMediaRedirectPolicy.maximumRedirects else {
                throw TransportError.tooManyRedirects(limit: WebDAVMediaRedirectPolicy.maximumRedirects)
            }
            guard let location = result.response.value(forHTTPHeaderField: "Location"), !location.isEmpty else {
                throw TransportError.invalidOrigin(reason: "media redirect lacked a location")
            }
            (currentURL, anonymous) = try WebDAVMediaRedirectPolicy.target(
                location: location, previous: currentURL, root: root, alreadyAnonymous: anonymous
            )
        }
        throw TransportError.tooManyRedirects(limit: WebDAVMediaRedirectPolicy.maximumRedirects)
    }

    private func executeAnonymousMediaGET(
        request: URLRequest,
        sourceKey: TransportSessionKey,
        maxResponseBytes: Int
    ) async throws -> TransportDataResponse {
        guard let url = request.url, let origin = TransportOrigin(url: url), origin.isSecure else {
            throw TransportError.invalidOrigin(reason: "invalid anonymous media origin")
        }
        // Build afresh; never copy auth, cookies, Referer or account headers.
        var clean = URLRequest(url: url)
        clean.httpMethod = "GET"
        clean.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        for header in ["Range", "Accept-Encoding", "If-Match", "If-Unmodified-Since"] {
            clean.setValue(request.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        let session = try await registry.mediaSession(for: sourceKey, origin: origin)
        return try await session.data(for: clean, maxResponseBytes: maxResponseBytes, followRedirects: false)
    }

    private func execute(
        requestBuilder: (URL) -> URLRequest,
        url: URL,
        sessionKey: TransportSessionKey,
        credential: WebDAVCredential,
        trustPolicy: TrustPolicy,
        maxResponseBytes: Int,
        followRedirects: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        guard let origin = TransportOrigin(url: url), origin == sessionKey.origin else {
            throw TransportError.invalidOrigin(reason: "request URL does not match the session key's origin")
        }
        // Reject any reusable credential over cleartext *before* touching
        // the network or even constructing the authenticated request.
        if let rejection = CredentialPreflight.validate(credential: credential, origin: origin) {
            throw rejection
        }

        var request = requestBuilder(url)
        if case .bearerToken(let token) = credential {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let session = try await registry.session(
            for: sessionKey,
            credential: credential,
            trustPolicy: trustPolicy
        )
        let result = try await session.data(
            for: request, maxResponseBytes: maxResponseBytes, followRedirects: followRedirects
        )
        return (result.data, result.response)
    }

    private func validateAuthenticationStatus(_ response: HTTPURLResponse) throws {
        // Only 401 (Unauthorized) is a credential-authentication failure. 403
        // (Forbidden) is authenticated-but-not-permitted: it is left to flow to
        // each method's status guard as a `protocolError(status: 403)` so it can
        // map to `.permissionDenied` (a distinct, terminal error) rather than
        // being conflated with an auth failure.
        if response.statusCode == 401 {
            throw TransportError.authenticationFailed(reason: "server rejected the request")
        }
    }
}
