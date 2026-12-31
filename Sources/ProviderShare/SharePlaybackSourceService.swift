import Foundation
import CryptoKit
import CoreModels
import CoreNetworking
import MediaTransportCore

struct SharePlaybackSourceService: Sendable {
    private let store: ShareLibraryStore
    private let streamProber: NetworkFileStreamProbing?
    private let accountID: String
    private let credentialRevision: CredentialRevision

    init(
        store: ShareLibraryStore,
        streamProber: NetworkFileStreamProbing?,
        accountID: String,
        credentialRevision: CredentialRevision
    ) {
        self.store = store
        self.streamProber = streamProber
        self.accountID = accountID
        self.credentialRevision = credentialRevision
    }

    func networkFileLocator(for relativePath: String) async throws -> NetworkFileLocator {
        let entry = try await openingEntry(for: relativePath)
        return try networkFileLocator(for: relativePath, entry: entry)
    }

    private func openingEntry(for relativePath: String) async throws -> RemoteFileEntry {
        HandoffDiagnostics.emit(
            "shareLocator file=\(HandoffDiagnostics.correlationID(relativePath)) stage=statForOpening"
        )
        return try await store.statForOpening(relativePath: relativePath)
    }

    func networkDiscLocator(for indexPath: String) async throws -> NetworkDiscLocator {
        let directory = (indexPath as NSString).deletingLastPathComponent
        let entries = try await store.rawEntries(inDirectory: directory)
        guard let disc = try await ShareBluRayFolder.discover(in: directory, entries: entries, list: {
            try await store.rawEntries(inDirectory: $0)
        }), disc.indexPath == indexPath else {
            throw MediaTransportError.sourceChanged(reason: "Blu-ray folder structure changed")
        }
        var inventory = [disc.index]
        inventory += disc.entries.filter {
            $0.kind == .file && $0.name.caseInsensitiveCompare("MovieObject.bdmv") == .orderedSame
        }
        let javaMenus = DiscMenuInspection.supportsJavaMenus
        let folders = ["playlist", "clipinf", "stream", "auxdata", "backup"] + (javaMenus ? ["bdjo", "jar"] : [])
        for folder in disc.entries where folder.kind == .directory
            && folders.contains(folder.name.lowercased()) {
            try Task.checkCancellation()
            let children = try await store.rawEntries(inDirectory: folder.relativePath)
            guard children.count <= 4_096 - inventory.count else {
                throw MediaTransportError.unsupportedCapability("Blu-ray folder file limit")
            }
            if folder.name.lowercased() == "backup" {
                inventory += children.filter {
                    $0.kind == .file && ["index.bdmv", "movieobject.bdmv"].contains($0.name.lowercased())
                }
                for backup in children where backup.kind == .directory &&
                    (["playlist", "clipinf"] + (javaMenus ? ["bdjo"] : [])).contains(backup.name.lowercased()) {
                    let files = try await store.rawEntries(inDirectory: backup.relativePath)
                    guard files.count <= 4_096 - inventory.count else {
                        throw MediaTransportError.unsupportedCapability("Blu-ray folder file limit")
                    }
                    let ext = ["playlist": "mpls", "clipinf": "clpi", "bdjo": "bdjo"][backup.name.lowercased()]
                    inventory += files.filter { $0.kind == .file && ($0.name as NSString).pathExtension.lowercased() == ext }
                }
                continue
            }
            if folder.name.lowercased() == "jar" {
                var pending = [(path: folder.relativePath, depth: 0)]
                var inspected = inventory.count
                while let level = pending.popLast() {
                    try Task.checkCancellation()
                    guard level.depth <= 8 else {
                        throw MediaTransportError.unsupportedCapability("Blu-ray Java resource limit")
                    }
                    let resources = level.depth == 0 ? children
                        : try await store.rawEntries(inDirectory: level.path)
                    guard resources.count <= 4_096 - inspected else {
                        throw MediaTransportError.unsupportedCapability("Blu-ray Java resource limit")
                    }
                    inspected += resources.count
                    for entry in resources {
                        guard (entry.relativePath as NSString).deletingLastPathComponent == level.path else {
                            throw MediaTransportError.protocolViolation(reason: "disc resource outside directory")
                        }
                        if entry.kind == .file {
                            inventory.append(entry)
                        } else if entry.kind == .directory {
                            pending.append((entry.relativePath, level.depth + 1))
                        }
                    }
                }
                continue
            }
            let extensions = [
                "playlist": ["mpls"], "clipinf": ["clpi"], "stream": ["m2ts"],
                "auxdata": ["bdmv", "otf", "ttf"], "bdjo": ["bdjo"]
            ][folder.name.lowercased()] ?? []
            inventory += children.filter {
                $0.kind == .file && extensions.contains(($0.name as NSString).pathExtension.lowercased())
            }
        }
        guard inventory.contains(where: { ($0.name as NSString).pathExtension.lowercased() == "mpls" }),
              inventory.contains(where: { ($0.name as NSString).pathExtension.lowercased() == "m2ts" }) else {
            throw MediaTransportError.unsupportedCapability("Blu-ray folder lacks playlists or clips")
        }
        let prefix = directory.isEmpty ? "" : directory + "/"
        var files: [NetworkDiscLocator.File] = []
        for entry in inventory {
            try Task.checkCancellation()
            guard entry.relativePath.hasPrefix(prefix) else {
                throw MediaTransportError.protocolViolation(reason: "disc entry outside directory")
            }
            let locator: NetworkFileLocator
            if entry.size != nil, entry.strongETag != nil || entry.modifiedAt != nil {
                locator = try networkFileLocator(for: entry.relativePath, entry: entry)
            } else {
                locator = try await networkFileLocator(for: entry.relativePath)
            }
            files.append(try .init(
                path: "BDMV/" + entry.relativePath.dropFirst(prefix.count),
                locator: locator
            ))
        }
        if javaMenus, !directory.isEmpty, disc.entries.contains(where: {
            $0.kind == .directory && $0.name.caseInsensitiveCompare("BDJO") == .orderedSame
        }) {
            let parent = (directory as NSString).deletingLastPathComponent
            let siblings = try await store.rawEntries(inDirectory: parent)
            for certificate in siblings where certificate.kind == .directory
                && certificate.name.caseInsensitiveCompare("CERTIFICATE") == .orderedSame {
                guard (certificate.relativePath as NSString).deletingLastPathComponent == parent else {
                    throw MediaTransportError.protocolViolation(reason: "disc identity outside directory")
                }
                let entries = try await store.rawEntries(inDirectory: certificate.relativePath)
                var identities = entries.filter {
                    $0.kind == .file && $0.name.caseInsensitiveCompare("id.bdmv") == .orderedSame
                }
                for backup in entries where backup.kind == .directory
                    && backup.name.caseInsensitiveCompare("BACKUP") == .orderedSame {
                    guard (backup.relativePath as NSString).deletingLastPathComponent == certificate.relativePath else {
                        throw MediaTransportError.protocolViolation(reason: "disc identity backup outside directory")
                    }
                    identities += try await store.rawEntries(inDirectory: backup.relativePath).filter {
                        $0.kind == .file && $0.name.caseInsensitiveCompare("id.bdmv") == .orderedSame
                    }
                }
                let prefix = parent.isEmpty ? "" : parent + "/"
                for entry in identities {
                    let path = String(entry.relativePath.dropFirst(prefix.count))
                    guard entry.relativePath.hasPrefix(prefix),
                          ["certificate/id.bdmv", "certificate/backup/id.bdmv"].contains(path.lowercased()) else {
                        throw MediaTransportError.protocolViolation(reason: "disc identity outside directory")
                    }
                    let locator: NetworkFileLocator
                    if entry.size != nil, entry.strongETag != nil || entry.modifiedAt != nil {
                        locator = try networkFileLocator(for: entry.relativePath, entry: entry)
                    } else {
                        locator = try await networkFileLocator(for: entry.relativePath)
                    }
                    files.append(try .init(path: path, locator: locator))
                }
            }
        }
        guard let anchor = files.first?.locator else {
            throw MediaTransportError.protocolViolation(reason: "disc index missing")
        }
        return try NetworkDiscLocator(anchor: anchor, files: files)
    }

    func playbackOpening(
        for relativePath: String, reuseDirectoryMetadata: Bool
    ) async throws -> (locator: NetworkFileLocator, directoryEntries: [RemoteFileEntry]?, revision: String?) {
        func checked(_ entry: RemoteFileEntry) throws -> (locator: NetworkFileLocator, revision: String?) {
            (try networkFileLocator(for: relativePath, entry: entry), fileRevision(for: relativePath, entry: entry))
        }
        let stat = reuseDirectoryMetadata ? nil : try await checked(openingEntry(for: relativePath))
        let directory = (relativePath as NSString).deletingLastPathComponent
        let entries = try await sidecarDirectoryEntries(directory)
        try Task.checkCancellation()
        let matchingEntries = entries?.filter { $0.relativePath == relativePath } ?? []
        let opening: (locator: NetworkFileLocator, revision: String?)
        if let stat {
            opening = stat
        } else if matchingEntries.count == 1, let entry = matchingEntries.first,
           entry.kind == .file, entry.size != nil,
           entry.strongETag != nil || entry.modifiedAt != nil {
            opening = try checked(entry)
        } else {
            HandoffDiagnostics.emit(
                "shareLocator file=\(HandoffDiagnostics.correlationID(relativePath)) stage=listingFallback"
                    + " listed=\(entries != nil) matches=\(matchingEntries.count)"
            )
            opening = try await checked(openingEntry(for: relativePath))
        }
        try Task.checkCancellation()
        return (opening.locator, entries, opening.revision)
    }

    func currentFileRevision(for relativePath: String) async throws -> String? {
        do {
            let entry = try await store.statForOpening(relativePath: relativePath)
            return fileRevision(for: relativePath, entry: entry)
        } catch {
            if Task.isCancelled || error is CancellationError || error as? MediaTransportError == .cancelled {
                throw CancellationError()
            }
            return nil
        }
    }

    /// An in-place replacement can preserve path, size and modification time. Only a transport
    /// revision distinguishes those files.
    private func fileRevision(for path: String, entry: RemoteFileEntry) -> String? {
        guard entry.relativePath == path, entry.kind == .file, let size = entry.size else { return nil }
        let validator: String
        if let etag = entry.strongETag { validator = "etag:\(etag)" }
        else if let token = entry.changeToken { validator = "change:\(token)" }
        else { return nil }
        let identity = [accountID, path, String(size), validator].joined(separator: "\0")
        return Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }

    private func networkFileLocator(
        for relativePath: String, entry: RemoteFileEntry
    ) throws -> NetworkFileLocator {
        let diagnostic = Self.metadataDiagnostic(relativePath: relativePath, entry: entry)
        HandoffDiagnostics.emit(diagnostic)
        guard entry.kind == .file, let size = entry.size else {
            HandoffDiagnostics.emit("\(diagnostic) rejected=missingFileSize")
            throw MediaTransportError.protocolViolation(
                reason: "network file lacks a stable size"
            )
        }
        let identity: RemoteFileIdentity
        if let strongETag = entry.strongETag {
            identity = try RemoteFileIdentity(kind: .strongETag, value: strongETag)
        } else if let modifiedAt = entry.modifiedAt {
            identity = try RemoteFileIdentity(kind: .modificationTime, modifiedAt: modifiedAt)
        } else {
            HandoffDiagnostics.emit("\(diagnostic) rejected=missingIdentity")
            throw MediaTransportError.protocolViolation(
                reason: "network file lacks a stable identity (no strong ETag or modification time)"
            )
        }

        let representation = try RemoteFileRepresentation(
            size: size,
            identity: identity,
            consistency: .changeDetecting
        )
        return try NetworkFileLocator(
            accountID: accountID,
            sourceID: accountID,
            credentialRevision: credentialRevision,
            relativePath: relativePath,
            representation: representation,
            formatHint: MediaFormatHint(
                container: (relativePath as NSString).pathExtension,
                mimeType: entry.mimeType
            )
        )
    }

    static func metadataDiagnostic(relativePath: String, entry: RemoteFileEntry) -> String {
        "shareLocator file=\(HandoffDiagnostics.correlationID(relativePath)) stage=metadata"
            + " isFile=\(entry.kind == .file) size=\(entry.size.map(String.init) ?? "missing")"
            + " strongETag=\(entry.strongETag != nil) modifiedAt=\(entry.modifiedAt != nil)"
    }

    static func diagnosticErrorCode(_ error: Error) -> String {
        if let error = error as? MediaTransportError { return "transport.\(error.description)" }
        if let error = error as? AppError { return "app.\(HandoffDiagnostics.errorCode(error))" }
        if error is CancellationError { return "cancelled" }
        if let error = error as? MediaSourceModelError {
            let code: String = switch error {
            case .emptyIdentifier: "emptyIdentifier"
            case .invalidHost: "invalidHost"
            case .invalidPort: "invalidPort"
            case .invalidRootPath: "invalidRootPath"
            case .invalidRelativePath: "invalidRelativePath"
            case .invalidFileSize: "invalidFileSize"
            case .invalidRepresentationIdentity: "invalidRepresentationIdentity"
            case .transportOptionsMismatch: "transportOptionsMismatch"
            case .unsupportedProvider: "unsupportedProvider"
            case .unsupportedScheme: "unsupportedScheme"
            case .invalidOrigin: "invalidOrigin"
            case .missingHost: "missingHost"
            case .credentialBearingURL: "credentialBearingURL"
            case .sensitiveQueryItem: "sensitiveQueryItem"
            case .urlFragmentNotAllowed: "urlFragmentNotAllowed"
            }
            return "model.\(code)"
        }
        let native = error as NSError
        switch native.domain {
        case NSURLErrorDomain: return "url.\(native.code)"
        case NSPOSIXErrorDomain: return "posix.\(native.code)"
        case NSCocoaErrorDomain: return "cocoa.\(native.code)"
        default: return "unknown"
        }
    }

    func discoverSidecarSubtitles(
        forVideoRelPath relPath: String,
        exactStemOnly: Bool = false,
        requiresCompleteResult: Bool = false
    ) async throws -> [MediaTrack] {
        let video = ShareBluRayFolder.classificationPath(relPath)
        let directory = (video as NSString).deletingLastPathComponent
        let entries = try await sidecarDirectoryEntries(directory, requiresCompleteResult: requiresCompleteResult)
        return try await discoverSidecarSubtitles(
            forVideoRelPath: relPath, exactStemOnly: exactStemOnly, directoryEntries: entries,
            requiresCompleteResult: requiresCompleteResult
        )
    }

    private func matchingSidecars(
        forVideoRelPath relPath: String, exactStemOnly: Bool,
        directoryEntries ownEntries: [RemoteFileEntry]?, requiresCompleteResult: Bool
    ) async throws -> [(path: String, sidecar: ShareMediaParser.Sidecar)] {
        try Task.checkCancellation()
        let dir = (relPath as NSString).deletingLastPathComponent
        let videoStem = ShareMediaParser.videoStem((relPath as NSString).lastPathComponent)

        var candidates: [(dir: String, name: String, dedicated: Bool)] = []
        var seenCandidateKeys = Set<String>()
        let subFolderNames = ownEntries.map { entries in
            Set(entries.filter {
                $0.kind != .file && ["subs", "subtitles"].contains($0.name.lowercased())
            }.map(\.name)).sorted()
        } ?? ["Subs", "Subtitles", "subs", "subtitles"]
        let subDirs = subFolderNames.map { sub in dir.isEmpty ? sub : "\(dir)/\(sub)" }
        for (listDir, dedicated) in [(dir, false)] + subDirs.map({ ($0, true) }) {
            let entries = dedicated
                ? try await sidecarDirectoryEntries(listDir, requiresCompleteResult: requiresCompleteResult)
                : ownEntries
            guard let entries else { continue }
            for entry in entries where entry.kind != .directory && ShareMediaParser.isSubtitleFile(entry.name) {
                let key = "\(listDir.lowercased())/\(entry.name.lowercased())"
                guard seenCandidateKeys.insert(key).inserted else { continue }
                candidates.append((listDir, entry.name, dedicated))
            }
        }
        return candidates.compactMap { candidateDir, name, dedicated in
            guard let sidecar = ShareMediaParser.parseSidecar(name) else { return nil }
            let matches = exactStemOnly
                ? sidecar.stem.caseInsensitiveCompare(videoStem) == .orderedSame
                : Self.sidecarMatchesVideo(
                    sidecarStem: sidecar.stem, videoStem: videoStem, dedicatedFolder: dedicated
                )
            guard matches else { return nil }
            return (candidateDir.isEmpty ? name : "\(candidateDir)/\(name)", sidecar)
        }
    }

    func externalSubtitleURLs(
        forVideoRelPath relPath: String, exactStemOnly: Bool,
        directoryEntries: [RemoteFileEntry]?, player: ExternalPlayer
    ) async throws -> [URL] {
        guard player != .custom else { return [] }
        let candidates = try await matchingSidecars(
            forVideoRelPath: relPath, exactStemOnly: exactStemOnly,
            directoryEntries: directoryEntries, requiresCompleteResult: false
        ).filter { $0.sidecar.ext == "srt" }.prefix(player == .vlc ? 1 : 8)
        var urls: [URL] = []
        for candidate in candidates {
            try Task.checkCancellation()
            do {
                let locator = try await networkFileLocator(for: candidate.path)
                let url = try await store.externalPlaybackURL(for: locator, player: player)
                guard ExternalPlayerURL.isSupportedMediaURL(url, player: player, allowPassword: true) else {
                    throw MediaTransportError.unsupportedCapability("external subtitle URL")
                }
                urls.append(url)
            } catch {
                if error is CancellationError || (error as? MediaTransportError) == .cancelled { throw error }
                try Task.checkCancellation()
                PlozzLog.playback.error("share.sidecars external subtitle unavailable")
            }
        }
        return urls
    }

    func externalSubtitleLocators(
        forVideoRelPath relPath: String, exactStemOnly: Bool,
        directoryEntries: [RemoteFileEntry]?, player: ExternalPlayer
    ) async throws -> [NetworkFileLocator] {
        let candidates = try await matchingSidecars(
            forVideoRelPath: relPath, exactStemOnly: exactStemOnly,
            directoryEntries: directoryEntries, requiresCompleteResult: false
        ).filter { $0.sidecar.ext == "srt" }.prefix(player == .vlc ? 1 : 8)
        var locators: [NetworkFileLocator] = []
        for candidate in candidates {
            do {
                locators.append(try await networkFileLocator(for: candidate.path))
            } catch {
                if error is CancellationError || (error as? MediaTransportError) == .cancelled { throw error }
                try Task.checkCancellation()
                PlozzLog.playback.error("share.sidecars external subtitle identity unavailable")
            }
        }
        return locators
    }

    func discoverSidecarSubtitles(
        forVideoRelPath relPath: String,
        exactStemOnly: Bool,
        directoryEntries ownEntries: [RemoteFileEntry]?,
        requiresCompleteResult: Bool = false
    ) async throws -> [MediaTrack] {
        var candidates = try await matchingSidecars(
            forVideoRelPath: ShareBluRayFolder.classificationPath(relPath), exactStemOnly: exactStemOnly,
            directoryEntries: ownEntries, requiresCompleteResult: requiresCompleteResult
        )
        if ShareBluRayFolder.isIndex(relPath) {
            let parent = (relPath as NSString).deletingLastPathComponent
            let folders = try await sidecarDirectoryEntries(parent, requiresCompleteResult: requiresCompleteResult)
            if let stream = folders?.first(where: { $0.kind == .directory && $0.name.lowercased() == "stream" }) {
                let path = parent.isEmpty ? stream.name : "\(parent)/\(stream.name)"
                let files = try await sidecarDirectoryEntries(path, requiresCompleteResult: requiresCompleteResult) ?? []
                let clips = Set(files.filter {
                    $0.kind == .file && $0.name.lowercased().hasSuffix(".m2ts")
                }.map { ShareMediaParser.videoStem($0.name).lowercased() })
                for file in files where file.kind == .file && ShareMediaParser.isSubtitleFile(file.name) {
                    guard var sidecar = ShareMediaParser.parseSidecar(file.name),
                          clips.contains(sidecar.stem.lowercased()) else { continue }
                    sidecar.discClipID = sidecar.stem
                    candidates.append(("\(path)/\(file.name)", sidecar))
                }
            }
        }
        guard !candidates.isEmpty else { return [] }

        var tracks: [MediaTrack] = []
        var totalBytes = 0
        var nextID = 5_000
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("plozz-sidecars", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        } catch {
            PlozzLog.playback.error("share.sidecars temporary directory unavailable")
            if requiresCompleteResult { throw error }
            return []
        }

        for (relSidecar, sidecar) in candidates {
            try Task.checkCancellation()
            if requiresCompleteResult, tracks.count >= 64 { throw AppError.invalidResponse }

            let name = (relSidecar as NSString).lastPathComponent
            let data: Data
            do {
                data = try await store.readFile(relSidecar)
            } catch {
                if error is CancellationError || (error as? MediaTransportError) == .cancelled {
                    throw error
                }
                try Task.checkCancellation()
                PlozzLog.playback.error("share.sidecars read unavailable")
                if requiresCompleteResult { throw error }
                continue
            }
            try Task.checkCancellation()
            totalBytes += data.count
            if requiresCompleteResult, totalBytes > 64 * 1_024 * 1_024 { throw AppError.invalidResponse }
            guard !data.isEmpty else {
                if requiresCompleteResult { throw AppError.invalidResponse }
                continue
            }
            let stableKey = String("\(accountID)|\(credentialRevision)|\(relSidecar)".hashValue.magnitude, radix: 16)
            let localURL = tempDir.appendingPathComponent("\(stableKey)-\(name)")
            do {
                try data.write(to: localURL, options: .atomic)
            } catch {
                PlozzLog.playback.error("share.sidecars temporary file write failed")
                if requiresCompleteResult { throw error }
                continue
            }
            let language = sidecar.language
            let langName = language.flatMap { SubtitleLanguageCatalog.displayName(forCode: $0) }
            var title = langName ?? language ?? "Subtitle"
            if sidecar.isForced { title += " (Forced)" }
            if sidecar.isSDH { title += " (SDH)" }
            var track = MediaTrack(
                id: nextID,
                kind: .subtitle,
                displayTitle: title,
                language: language,
                codec: sidecar.ext,
                isForced: sidecar.isForced,
                isHearingImpaired: sidecar.isSDH,
                deliverySource: .localFile(localURL),
                isImageBasedSubtitle: false,
                isExternal: true
            )
            track.discClipID = sidecar.discClipID
            tracks.append(track)
            nextID += 1
        }
        return tracks
    }

    private func sidecarDirectoryEntries(
        _ directory: String, requiresCompleteResult: Bool = false
    ) async throws -> [RemoteFileEntry]? {
        do {
            try Task.checkCancellation()
            return try await store.rawEntries(inDirectory: directory)
        } catch {
            if error is CancellationError || (error as? MediaTransportError) == .cancelled {
                throw error
            }
            try Task.checkCancellation()
            let code = Self.diagnosticErrorCode(error)
            HandoffDiagnostics.emit(
                "shareLocator directory=\(HandoffDiagnostics.correlationID(directory))"
                    + " stage=listing event=failed error=\(code)"
            )
            PlozzLog.playback.error("share.sidecars directory listing unavailable: \(code)")
            if requiresCompleteResult { throw error }
            return nil
        }
    }

    static func sidecarMatchesVideo(sidecarStem: String, videoStem: String, dedicatedFolder: Bool) -> Bool {
        if sidecarStem.caseInsensitiveCompare(videoStem) == .orderedSame { return true }
        guard dedicatedFolder else { return false }
        return isPrefixAtBoundary(sidecarStem, of: videoStem)
            || isPrefixAtBoundary(videoStem, of: sidecarStem)
    }

    private static func isPrefixAtBoundary(_ prefix: String, of whole: String) -> Bool {
        guard prefix.count < whole.count, whole.hasPrefix(prefix) else { return false }
        let nextIndex = whole.index(whole.startIndex, offsetBy: prefix.count)
        let next = whole[nextIndex]
        return next == "." || next == " " || next == "-" || next == "_"
    }

    func measureStreamProbeIfEnabled(itemID: String) {
        guard ProcessInfo.processInfo.environment["PLZXPROBE"] == "1",
              let prober = streamProber else { return }
        Task.detached(priority: .utility) {
            await ProbeMeasurementGate.shared.noteActivity()
            try? await Task.sleep(for: .seconds(4))
            guard await ProbeMeasurementGate.shared.tryStartIfIdle(idleFor: 4) else { return }
            defer { Task { await ProbeMeasurementGate.shared.finish() } }
            guard let relPath = await self.store.path(forItemID: itemID) else { return }
            let ext = (relPath as NSString).pathExtension.lowercased()
            let videoExts: Set<String> = ["mkv", "mp4", "m4v", "mov", "avi", "ts", "m2ts", "mts", "webm"]
            guard videoExts.contains(ext),
                  let locator = try? await self.networkFileLocator(for: relPath) else { return }
            let name = (relPath as NSString).lastPathComponent
            let start = Date()
            let facts = await prober.probe(locator: locator)
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            if let f = facts {
                HandoffDiagnostics.emit("PROBE ok file=\(name) container=\(ext) elapsed=\(ms)ms range=\(f.videoRangeType ?? "-") res=\(f.videoWidth ?? 0)x\(f.videoHeight ?? 0) vcodec=\(f.videoCodec ?? "-") acodec=\(f.audioCodec ?? "-") ch=\(f.audioChannels ?? 0) atmos=\(f.audioIsAtmos) dur=\(Int(f.durationSeconds ?? 0))s")
            } else {
                HandoffDiagnostics.emit("PROBE FAILED file=\(name) container=\(ext) elapsed=\(ms)ms")
            }
        }
    }
}

/// Each probe blocks a thread, so concurrent probes during browsing can exhaust Swift's cooperative
/// thread pool.
private actor ProbeMeasurementGate {
    static let shared = ProbeMeasurementGate()
    private var inFlight = false
    private var completed = 0
    private var lastStart = Date.distantPast
    private var lastActivity = Date.distantPast
    private let maxTotal = 12
    private let minInterval: TimeInterval = 6

    func noteActivity() { lastActivity = Date() }

    func tryStartIfIdle(idleFor: TimeInterval) -> Bool {
        let now = Date()
        guard !inFlight, completed < maxTotal,
              now.timeIntervalSince(lastActivity) >= idleFor,
              now.timeIntervalSince(lastStart) >= minInterval else { return false }
        inFlight = true
        lastStart = now
        return true
    }

    func finish() {
        inFlight = false
        completed += 1
    }
}
