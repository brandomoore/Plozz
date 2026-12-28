import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One small, atomic thumbnail per server identity. URLs contain no credentials,
/// local paths or server addresses and change when the actual image bytes change.
public struct ProfilePhotoCache: Sendable {
    public static let scheme = ProfilePhotoSource.cachedPhotoScheme
    public static let shared = Self(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ServerProfilePhotos", isDirectory: true))
    let directory: URL

    public struct Snapshot: Sendable {
        public let url: URL
        package let thumbnail: Data
    }

    /// A synced subscription can arrive without a device-local revision.
    package func latest(for source: ProfilePhotoSource) throws -> Snapshot? {
        let owner = try Self.owner(source)
        let data: Data
        do { data = try Data(contentsOf: directory.appendingPathComponent(owner)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        let revision = String(decoding: data.prefix(64), as: UTF8.self)
        guard data.count > 64, let url = URL(string: "\(Self.scheme)://\(owner)/\(revision)"),
              try location(url).1 == data.prefix(64) else { throw AppError.invalidResponse }
        return Snapshot(url: url, thumbnail: Data(data.dropFirst(64)))
    }

    @MainActor
    package func refresh(_ photo: ServerProfilePhoto?, source: ProfilePhotoSource,
                         check: @MainActor () throws -> Void) async throws -> Snapshot? {
        try check()
        let snapshot: Snapshot?
        if case .publicURL(let url) = photo, let probe = ServerProfilePhoto.gravatarPhotoProbe(url) {
            do { snapshot = try await prepare(.publicURL(probe), source: source) }
            catch AppError.notFound { snapshot = nil }
        } else if case .publicURL(let url) = photo, ServerProfilePhoto.isDefaultAvatar(url) {
            snapshot = nil
        } else if let photo {
            snapshot = try await prepare(photo, source: source)
        } else {
            snapshot = nil
        }
        try check()
        if let snapshot {
            try save(snapshot)
        } else {
            let file = directory.appendingPathComponent(try Self.owner(source))
            do { try FileManager.default.removeItem(at: file) }
            catch CocoaError.fileNoSuchFile { return nil }
        }
        return snapshot
    }

    public func prepare(_ photo: ServerProfilePhoto, source: ProfilePhotoSource) async throws -> Snapshot {
        let data: Data
        switch photo {
        case .bytes(let bytes): data = bytes
        case .publicURL(let url):
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
                  url.user == nil, url.password == nil else { throw AppError.invalidResponse }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let (bytes, response) = try await Self.session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
            try http.validateSuccessStatus()
            guard response.expectedContentLength <= ServerProfilePhoto.maximumBytes else { throw AppError.invalidResponse }
            var body = Data()
            for try await byte in bytes {
                guard body.count < ServerProfilePhoto.maximumBytes else { throw AppError.invalidResponse }
                body.append(byte)
            }
            data = body
        }
        try Task.checkCancellation()
        guard !data.isEmpty, data.count <= ServerProfilePhoto.maximumBytes else { throw AppError.invalidResponse }
        let owner = try Self.owner(source)
        let revision = Self.digest(data)
        let url = URL(string: "\(Self.scheme)://\(owner)/\(revision)")!
        if let thumbnail = try? read(url), let cached = CGImageSourceCreateWithData(thumbnail as CFData, nil),
           CGImageSourceGetStatus(cached) == .statusComplete {
            return Snapshot(url: url, thumbnail: thumbnail)
        }
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(image, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 320
              ] as CFDictionary) else { throw AppError.invalidResponse }
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw AppError.invalidResponse }
        CGImageDestinationAddImage(dest, thumb, nil)
        guard CGImageDestinationFinalize(dest) else { throw AppError.invalidResponse }
        return Snapshot(url: url, thumbnail: buffer as Data)
    }

    /// Call only after rechecking the account and credential that initiated the fetch.
    public func save(_ snapshot: Snapshot) throws {
        let (file, revision) = try location(snapshot.url)
        if let current = try? Data(contentsOf: file), current == revision + snapshot.thumbnail { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try (revision + snapshot.thumbnail).write(to: file, options: .atomic)
    }

    public func read(_ url: URL, for source: ProfilePhotoSource) throws -> Data {
        guard try url.host == Self.owner(source) else { throw AppError.accessRestricted }
        return try read(url)
    }

    private static func owner(_ source: ProfilePhotoSource) throws -> String {
        digest(try JSONEncoder().encode([source.accountID, source.homeUserID]))
    }

    public func read(_ url: URL) throws -> Data {
        let (file, revision) = try location(url)
        let stored = try Data(contentsOf: file)
        guard stored.starts(with: revision) else { throw AppError.notFound }
        return Data(stored.dropFirst(revision.count))
    }

    private func location(_ url: URL) throws -> (URL, Data) {
        let hex = CharacterSet(charactersIn: "0123456789abcdef")
        let revision = String(url.path.dropFirst())
        guard url.scheme == Self.scheme, let owner = url.host, owner.utf8.count == 64, revision.utf8.count == 64,
              owner.unicodeScalars.allSatisfy(hex.contains), revision.unicodeScalars.allSatisfy(hex.contains)
        else { throw AppError.invalidResponse }
        return (directory.appendingPathComponent(owner), Data(revision.utf8))
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        return OfflineNetworkSession.make(configuration: config)
    }()
}
