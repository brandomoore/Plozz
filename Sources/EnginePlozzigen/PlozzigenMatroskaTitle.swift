import AetherEngine
import CoreModels
import CoreNetworking
import EngineTransport
import Foundation

extension MatroskaPicture {
    static func read(from url: URL, request: PlaybackRequest) async -> MatroskaPicture? {
        guard !request.isTranscoding, !request.isManifestStream, request.sourceProvider != .iptv,
              url.pathExtension.lowercased() == "mkv" ||
                ["matroska", "mkv"].contains(request.sourceMetadata?.container?.lowercased() ?? "") else { return nil }
        if url.isFileURL {
            do {
                let file = try FileHandle(forReadingFrom: url)
                defer { file.closeFile() }
                guard let data = try file.read(upToCount: prefixLength) else { return nil }
                return MatroskaPicture(prefix: data)
            } catch {
                PlozzLog.playback.debug("Could not inspect local Matroska framing")
                return nil
            }
        }
        guard HDR10PlusHTTPRangeSource.sameOrigin(url, url), !Task.isCancelled else { return nil }
        let limits = HDR10PlusProbeLimits(networkBytes: prefixLength, rangeBytes: prefixLength,
                                          requestTimeout: 0.75, wallTimeout: 0.75)
        let budget = HDR10PlusProbeBudget(limits: limits)
        let http = HDR10PlusHTTPRangeSource(url: url, budget: budget)
        let bytes = await PlozzigenStreamProbeExecutor.runBoundedProbe(
            reader: HDR10PlusAVIOReader(source: http, budget: budget), limits: limits, budget: budget
        ) { _, _, _ in
            guard let prefix = http.read(at: 0, count: prefixLength) else {
                throw URLError(.cannotLoadFromNetwork)
            }
            return prefix
        }
        return bytes.flatMap(MatroskaPicture.init(prefix:))
    }
}

public enum PlozzigenMatroskaTitle {
    public static func read(from url: URL) async -> String? {
        await read(from: url, configuration: .ephemeral)
    }

    static func read(from url: URL, configuration: URLSessionConfiguration) async -> String? {
        guard !Task.isCancelled,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased()), parts.host != nil else { return nil }
        var authorization: String?
        // The share credential is authorized only for this exact URL. Keep userinfo out of
        // URLSession and never forward the credential on redirect.
        if parts.user != nil || parts.password != nil {
            guard let user = parts.user, !user.isEmpty, !user.contains(":"), let password = parts.password
            else { return nil }
            authorization = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
            parts.user = nil
            parts.password = nil
        }
        guard let resource = parts.url else { return nil }
        let limits = HDR10PlusProbeLimits(
            networkBytes: 512 * 1024, rangeBytes: 64 * 1024, requestTimeout: 0.75, wallTimeout: 0.75
        )
        let budget = HDR10PlusProbeBudget(limits: limits)
        let http = HDR10PlusHTTPRangeSource(
            url: resource, budget: budget, configuration: configuration, authorization: authorization
        )
        let prefix = PrefixSource(http: http, count: limits.rangeBytes)
        let probe = await PlozzigenStreamProbeExecutor.runBoundedProbe(
            reader: HDR10PlusAVIOReader(source: prefix, budget: budget),
            formatHint: "matroska", limits: limits, budget: budget
        ) { source, limits, cancellation in
            try AetherEngine.probe(
                source: source, options: .init(skipsContainerAttachments: true), detecting: [],
                limits: limits, cancellation: cancellation
            )
        }
        guard let title = probe?.metadata.title, title.utf8.count <= 1024,
              !title.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return title
    }

    private final class PrefixSource: HDR10PlusRangeSource, @unchecked Sendable {
        let http: HDR10PlusHTTPRangeSource
        let count: Int
        private var bytes: Data?
        var size: Int64? { bytes.map { Int64($0.count) } }

        init(http: HDR10PlusHTTPRangeSource, count: Int) {
            self.http = http
            self.count = count
        }

        func read(at offset: Int64, count: Int) -> Data? {
            if bytes == nil { bytes = http.read(at: 0, count: self.count) }
            guard let bytes, offset >= 0 else { return nil }
            guard offset < bytes.count else { return Data() }
            let start = Int(offset)
            return bytes.subdata(in: start..<(start + min(count, bytes.count - start)))
        }

        func close() { http.close() }
    }
}
