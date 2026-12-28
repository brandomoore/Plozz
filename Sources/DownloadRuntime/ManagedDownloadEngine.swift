#if os(iOS) || os(macOS)
@preconcurrency import AVFoundation
import Foundation
import MediaDownloads
import CoreModels
import CoreNetworking

public enum PlozziOSBackgroundSessionBridge {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var completionHandlers: [String: () -> Void] = [:]

    public static func handleEvents(
        identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        lock.lock()
        completionHandlers[identifier] = completionHandler
        lock.unlock()
        activate()
    }

    public static func activate() {
        BackgroundDownloadSession.shared.activate()
        BackgroundHLSDownloadSession.shared.activate()
    }

    static func finishEvents(identifier: String) {
        lock.lock()
        let completionHandler = completionHandlers.removeValue(forKey: identifier)
        lock.unlock()
        DispatchQueue.main.async {
            completionHandler?()
        }
    }
}

private enum BackgroundDownloadSession {
    static let shared = BackgroundDownloadCoordinator(
        identifier: "com.thatcube.Plozz.downloads.managed"
    )
}

private enum BackgroundHLSDownloadSession {
    static let shared = BackgroundHLSDownloadCoordinator(
        identifier: "com.thatcube.Plozz.downloads.renditions"
    )
}

public struct ManagedDownloadEngine:
    MediaDownloadEngine,
    DownloadPolicyApplying,
    DownloadPersistentWorkCancelling
{
    public struct Resolution: Sendable {
        enum Resource: Sendable {
            case file(URL)
            case audioPackage(AudioPackage)
        }
        let resource: Resource
        let expectedDuration: TimeInterval?
        let cleanupURL: URL?
        var headers: [String: String] = [:]
        var singleFile: Bool = false
        var expectedBytes: Int64? = nil
        var expectedAudioLanguages: [String?]? = nil
        var didComplete: (@Sendable (URL) async throws -> Void)? = nil

        public init(
            url: URL, expectedDuration: TimeInterval?, cleanupURL: URL?,
            headers: [String: String] = [:], singleFile: Bool = false,
            expectedBytes: Int64? = nil,
            expectedAudioLanguages: [String?]? = nil,
            didComplete: (@Sendable (URL) async throws -> Void)? = nil
        ) {
            resource = .file(url)
            self.expectedDuration = expectedDuration
            self.cleanupURL = cleanupURL
            self.headers = headers
            self.singleFile = singleFile
            self.expectedBytes = expectedBytes
            self.expectedAudioLanguages = expectedAudioLanguages
            self.didComplete = didComplete
        }

        public init(audioPackage: AudioPackage, expectedDuration: TimeInterval?) {
            resource = .audioPackage(audioPackage)
            self.expectedDuration = expectedDuration
            cleanupURL = nil
        }
    }

    public struct AudioPackage: Sendable {
        let plan: OfflineAudioDownload.Plan
        let authorize: @Sendable () async throws -> Void
        let prepare: @Sendable (Int?) async throws -> Resolution
        let finishPreparation: @Sendable (Int?) async throws -> Void

        public init(plan: OfflineAudioDownload.Plan, authorize: @escaping @Sendable () async throws -> Void,
                    prepare: @escaping @Sendable (Int?) async throws -> Resolution,
                    finishPreparation: @escaping @Sendable (Int?) async throws -> Void) {
            self.plan = plan
            self.authorize = authorize
            self.prepare = prepare
            self.finishPreparation = finishPreparation
        }
    }

    public typealias SourceUpdater =
        @Sendable (ManagedHTTPDownloadSource) async throws -> Void
    public typealias PreparationProgressUpdater =
        @Sendable (Double?) async -> Void
    public typealias URLResolver =
        @Sendable (
            ManagedHTTPDownloadSource,
            String?,
            @escaping SourceUpdater,
            @escaping PreparationProgressUpdater
        ) async throws -> Resolution

    private let profileID: String
    private let registry: DownloadedMediaRegistry
    private let resolveURL: URLResolver
    private let authorize: @Sendable (DownloadedMediaRecord) async throws -> Void

    public init(
        profileID: String,
        registry: DownloadedMediaRegistry,
        authorize: @escaping @Sendable (DownloadedMediaRecord) async throws -> Void = { _ in },
        resolveURL: @escaping URLResolver
    ) {
        self.profileID = profileID
        self.registry = registry
        self.resolveURL = resolveURL
        self.authorize = authorize
        #if os(iOS)
        BackgroundDownloadSession.shared.activate()
        #endif
    }

    public func applyDownloadPolicy(_ policy: DownloadNetworkPolicy) {
        BackgroundDownloadSession.shared.apply(
            profileID: profileID,
            policy: policy
        )
        BackgroundHLSDownloadSession.shared.apply(
            profileID: profileID,
            policy: policy
        )
        Task {
            await ForegroundManagedDownloadCoordinator.shared.apply(
                profileID: profileID,
                policy: policy
            )
        }
    }

    public func discardPersistentWork(identityKey: String) async {
        #if os(iOS)
        await BackgroundDownloadSession.shared.discard(
            profileID: profileID,
            identityKey: identityKey
        )
        #endif
        await BackgroundHLSDownloadSession.shared.discard(
            profileID: profileID,
            identityKey: identityKey
        )
    }

    public func download(
        record: DownloadedMediaRecord,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        guard let source = record.managedHTTPSource else {
            throw BackgroundDownloadError.missingSource
        }
        try await authorize(record)
        let diagnosticKey = HandoffDiagnostics.isEnabled
            ? HandoffDiagnostics.correlationID(record.identityKey) : "disabled"
        HandoffDiagnostics.emit(
            "download RESOLVE key=\(diagnosticKey) provider=\(source.provider.rawValue)"
                + " original=\(source.quality == .original)"
        )
        let resolution = try await resolveURL(
            source,
            record.snapshot.sourceUserID,
            { updatedSource in
                try Task.checkCancellation()
                try await authorize(record)
                try await registry.setManagedHTTPSource(
                    identityKey: record.identityKey,
                    source: updatedSource
                )
            },
            { fraction in
                guard !Task.isCancelled else { return }
                try? await registry.updatePreparationProgress(
                    identityKey: record.identityKey,
                    fraction: fraction
                )
            }
        )
        try Task.checkCancellation()
        try await authorize(record)
        let bytes: Int64
        if case .audioPackage(let package) = resolution.resource {
            bytes = try await OfflineAudioDownload.download(
                plan: package.plan, to: destination, authorize: package.authorize,
                transfer: { trackID, file, progress in
                    try await package.authorize()
                    let artifact = try await package.prepare(trackID)
                    try await package.authorize()
                    var artifactRecord = record
                    artifactRecord.localFileName = file.lastPathComponent
                    return try await transfer(
                        resolution: artifact, record: artifactRecord, to: file,
                        audioOnly: trackID != nil, onProgress: progress
                    )
                },
                finishPreparation: package.finishPreparation, onProgress: onProgress
            )
        } else {
            bytes = try await transfer(
                resolution: resolution, record: record, to: destination, onProgress: onProgress
            )
        }
        try Task.checkCancellation()
        try await authorize(record)
        return bytes
    }

    private func transfer(
        resolution: Resolution, record: DownloadedMediaRecord, to destination: URL,
        audioOnly: Bool = false,
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        guard let source = record.managedHTTPSource,
              case .file(let url) = resolution.resource else {
            throw BackgroundDownloadError.missingSource
        }
        let diagnosticKey = HandoffDiagnostics.isEnabled
            ? HandoffDiagnostics.correlationID(record.identityKey) : "disabled"
        if let expectedDuration = resolution.expectedDuration,
           expectedDuration > 0 {
            try? await registry.setRuntime(
                identityKey: record.identityKey,
                runtime: expectedDuration
            )
        }
        let usesProgressiveRendition =
            source.provider == .plex && source.quality != .original
        if case .constrained(let constraint) = source.quality,
           !usesProgressiveRendition, !resolution.singleFile {
            HandoffDiagnostics.emit("download TRANSFER key=\(diagnosticKey) mode=backgroundHLS")
            return try await BackgroundHLSDownloadSession.shared.download(
                profileID: profileID,
                identityKey: record.identityKey,
                localFileName: record.localFileName,
                title: record.snapshot.title,
                from: url,
                to: destination,
                constraint: constraint,
                includesAllAudioTracks: source.includesAllAudioTracks,
                includesTextSubtitleTracks: source.includesTextSubtitleTracks,
                onProgress: onProgress
            )
        }
        if usesProgressiveRendition {
            // Builds before progressive Plex renditions used AVAssetDownloadTask.
            // Cancel any persisted HLS task before reusing the same identity.
            await BackgroundHLSDownloadSession.shared.discard(
                profileID: profileID,
                identityKey: record.identityKey
            )
            if record.localFileName.lowercased().hasSuffix(".movpkg"),
               (
                   try? destination.resourceValues(
                       forKeys: [.isDirectoryKey]
                   ).isDirectory
               ) == true {
                try? FileManager.default.removeItem(at: destination)
            }
        }
        let transferredBytes: Int64
        if BackgroundDownloadSession.shared.usesForegroundTransfer(profileID: profileID) {
            HandoffDiagnostics.emit("download TRANSFER key=\(diagnosticKey) mode=rateLimitedHTTP")
            let policy = BackgroundDownloadSession.shared.policy(
                profileID: profileID
            )
            transferredBytes = try await ForegroundManagedDownloadCoordinator.shared
                .download(
                    profileID: profileID,
                    policy: policy,
                    from: url,
                    headers: resolution.headers,
                    expectedBytes: resolution.expectedBytes ?? (source.quality == .original ? record.totalBytes : nil),
                    original: source.quality == .original,
                    to: destination,
                    onProgress: onProgress
                )
        } else {
            HandoffDiagnostics.emit("download TRANSFER key=\(diagnosticKey) mode=backgroundHTTP")
            if FileManager.default.fileExists(
                atPath: destination.appendingPathExtension("source").path
            ) {
                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.removeItem(
                    at: destination.appendingPathExtension("source")
                )
            }
            transferredBytes = try await BackgroundDownloadSession.shared.download(
                profileID: profileID,
                identityKey: record.identityKey,
                localFileName: record.localFileName,
                from: url,
                headers: resolution.headers,
                to: destination,
                onProgress: onProgress
            )
        }
        if (usesProgressiveRendition && !audioOnly) || resolution.expectedAudioLanguages != nil {
            HandoffDiagnostics.emit("download VALIDATE key=\(diagnosticKey) mode=serverRendition")
            do {
                if usesProgressiveRendition && !audioOnly {
                    try await PlexRenditionValidator.validate(
                        fileURL: destination,
                        expectedDuration:
                            resolution.expectedDuration ?? record.snapshot.runtime
                    )
                }
                if let languages = resolution.expectedAudioLanguages {
                    let maximumHeight: Int?
                    if case .constrained(let constraint) = source.quality {
                        maximumHeight = constraint.maximumHeight
                    } else {
                        maximumHeight = nil
                    }
                    try await OfflineAudioRenditionValidator.validate(
                        fileURL: destination, expectedLanguages: languages,
                        expectedDuration: resolution.expectedDuration ?? record.snapshot.runtime,
                        maximumHeight: maximumHeight
                    )
                }
            } catch {
                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.removeItem(
                    at: destination.appendingPathExtension("source")
                )
                try? FileManager.default.removeItem(
                    at: destination.appendingPathExtension("resume")
                )
                await onProgress(0, record.totalBytes ?? 0)
                await removeRemotePreparation(at: resolution.cleanupURL)
                throw error
            }
        }
        await removeRemotePreparation(at: resolution.cleanupURL)
        if let expected = resolution.expectedBytes, expected != transferredBytes {
            throw BackgroundDownloadError.incompleteTransfer(expected: expected, actual: transferredBytes)
        }
        try await resolution.didComplete?(destination)
        HandoffDiagnostics.emit("download COMPLETE key=\(diagnosticKey) bytes=\(transferredBytes)")
        return transferredBytes
    }

    private func removeRemotePreparation(at url: URL?) async {
        guard let url else { return }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 20
        )
        request.httpMethod = "DELETE"
        _ = try? await OfflineNetworkSession.shared.data(for: request)
    }
}

private enum PlexRenditionValidator {
    enum ValidationError: LocalizedError {
        case unreadable
        case incomplete

        var errorDescription: String? { // l10n:content — LocalizedError protocol requires resolved text
            let resource: LocalizedStringResource
            switch self {
            case .unreadable:
                resource = "Plex returned a rendition that could not be opened."
            case .incomplete:
                resource = "Plex returned an incomplete rendition. Please retry the download."
            }
            return String(localized: resource) // l10n:content — LocalizedError requires resolved text.
        }
    }

    static func validate(
        fileURL: URL,
        expectedDuration: TimeInterval?
    ) async throws {
        let asset = AVURLAsset(url: fileURL)
        let duration: CMTime
        do {
            duration = try await asset.load(.duration)
        } catch {
            throw ValidationError.unreadable
        }
        let actual = duration.seconds
        guard actual.isFinite, actual > 0 else {
            throw ValidationError.unreadable
        }
        guard let expectedDuration, expectedDuration > 0 else { return }
        let tolerance = max(2, min(10, expectedDuration * 0.005))
        let minimumAcceptable = max(1, expectedDuration - tolerance)
        guard actual >= minimumAcceptable else {
            throw ValidationError.incomplete
        }

        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .video)
        } catch {
            throw ValidationError.unreadable
        }
        guard let track = tracks.first else {
            throw ValidationError.unreadable
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw ValidationError.unreadable
        }
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: nil
        )
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw ValidationError.unreadable
        }
        reader.add(output)
        let verificationStart = max(0, minimumAcceptable - 5)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: verificationStart, preferredTimescale: 600),
            duration: CMTime(
                seconds: max(1, actual - verificationStart),
                preferredTimescale: 600
            )
        )
        guard reader.startReading() else {
            throw ValidationError.unreadable
        }

        var latestSampleEnd = 0.0
        while let sample = output.copyNextSampleBuffer() {
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(
                sample
            )
            let sampleDuration = CMSampleBufferGetDuration(sample)
            let sampleEnd = sampleDuration.isValid
                ? CMTimeAdd(presentationTime, sampleDuration)
                : presentationTime
            let seconds = sampleEnd.seconds
            if seconds.isFinite {
                latestSampleEnd = max(latestSampleEnd, seconds)
            }
        }
        guard latestSampleEnd >= minimumAcceptable else {
            throw ValidationError.incomplete
        }
    }
}

private final class BackgroundHLSDownloadCoordinator:
            NSObject,
            AVAssetDownloadDelegate,
            URLSessionTaskDelegate,
            @unchecked Sendable
        {
            private struct Transfer {
                let destination: URL
                let estimatedBytes: Int64
                let onProgress: @Sendable (Int64, Int64) async -> Void
                var continuation: CheckedContinuation<Int64, Error>?
                var finalResult: Result<Int64, Error>?
                var stagedLocation: URL?
                var progressTask: Task<Void, Never>?
            }

            private struct SessionPolicy: Hashable {
                let allowsExpensiveNetwork: Bool
                let allowsConstrainedNetwork: Bool

                static let all: [Self] = [
                    .init(
                        allowsExpensiveNetwork: false,
                        allowsConstrainedNetwork: false
                    ),
                    .init(
                        allowsExpensiveNetwork: false,
                        allowsConstrainedNetwork: true
                    ),
                    .init(
                        allowsExpensiveNetwork: true,
                        allowsConstrainedNetwork: false
                    ),
                    .init(
                        allowsExpensiveNetwork: true,
                        allowsConstrainedNetwork: true
                    )
                ]

                var identifierSuffix: String {
                    "\(allowsExpensiveNetwork ? "expensive" : "wifi")."
                        + "\(allowsConstrainedNetwork ? "standard" : "low-data-paused")"
                }
            }

            private let identifier: String
            private let stagedLocationsKey = "PlozzBackgroundHLSStagedLocations"
            private let lock = NSLock()
            private var transfers: [String: Transfer] = [:]
            private var completedResults: [String: Result<Int64, Error>] = [:]
            private var discardedKeys: Set<String> = []
            private var policies: [String: DownloadNetworkPolicy] = [:]
            private var sessions: [SessionPolicy: AVAssetDownloadURLSession] = [:]

            init(identifier: String) {
                self.identifier = identifier
                super.init()
            }

            func activate() {
                for policy in SessionPolicy.all {
                    session(for: policy).getAllTasks { _ in }
                }
            }

            func apply(
                profileID: String,
                policy: DownloadNetworkPolicy
            ) {
                lock.withLock {
                    policies[profileID] = policy
                }
            }

            func download(
                profileID: String,
                identityKey: String,
                localFileName: String,
                title: String, // l10n:content — provider media title persisted with the transfer
                from url: URL,
                to destination: URL,
                constraint: DownloadRenditionConstraint,
                includesAllAudioTracks: Bool,
                includesTextSubtitleTracks: Bool,
                onProgress: @escaping @Sendable (Int64, Int64) async -> Void
            ) async throws -> Int64 {
                let descriptor = BackgroundTaskDescriptor(
                    profileID: profileID,
                    identityKey: identityKey,
                    localFileName: localFileName
                )
                let key = try descriptor.encoded()
                if FileManager.default.fileExists(atPath: destination.path) {
                    return max(1, Self.allocatedSize(of: destination))
                }
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration)
                let mediaSelections = try await Self.mediaSelections(
                    for: asset,
                    includesAllAudioTracks: includesAllAudioTracks,
                    includesTextSubtitleTracks: includesTextSubtitleTracks
                )
                let seconds = duration.seconds.isFinite ? max(1, duration.seconds) : 1
                let estimatedBytes = max(
                    1,
                    Int64(seconds * Double(constraint.maximumVideoBitrateBps) / 8 * 1.15)
                )

                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        lock.lock()
                        if let result = completedResults.removeValue(forKey: key) {
                            lock.unlock()
                            continuation.resume(with: result)
                            return
                        }
                        var transfer = transfers[key] ?? Transfer(
                            destination: destination,
                            estimatedBytes: estimatedBytes,
                            onProgress: onProgress,
                            progressTask: nil
                        )
                        if let result = transfer.finalResult {
                            let progressTask = transfer.progressTask
                            transfers.removeValue(forKey: key)
                            lock.unlock()
                            Task {
                                await progressTask?.value
                                continuation.resume(with: result)
                            }
                            return
                        }
                        transfer.continuation = continuation
                        transfers[key] = transfer
                        discardedKeys.remove(key)
                        lock.unlock()

                        let selectedSession = self.sessionForCurrentPolicy(
                            profileID: profileID
                        )
                        self.allTasks { [weak self] tasks in
                            guard let self else { return }
                            if let existing = tasks.first(where: {
                                backgroundTaskKey($0.taskDescription) == key
                            }) {
                                if self.hasTransfer(key) {
                                    existing.resume()
                                }
                                return
                            }
                            guard self.hasTransfer(key) else { return }
                            let task: URLSessionTask?
                            if mediaSelections.count > 1 {
                                task = selectedSession.aggregateAssetDownloadTask(
                                    with: asset,
                                    mediaSelections: mediaSelections,
                                    assetTitle: title,
                                    assetArtworkData: nil,
                                    options: nil
                                )
                            } else {
                                task = selectedSession.makeAssetDownloadTask(
                                    asset: asset,
                                    assetTitle: title,
                                    assetArtworkData: nil,
                                    options: nil
                                )
                            }
                            guard let task else {
                                self.finish(
                                    key: key,
                                    result: .failure(
                                        BackgroundDownloadError.unavailableRendition
                                    )
                                )
                                return
                            }
                            task.taskDescription = key
                            if self.hasTransfer(key) {
                                task.resume()
                            } else {
                                task.cancel()
                            }
                        }
                    }
                } onCancel: {
                    self.allTasks { tasks in
                        tasks.first { backgroundTaskKey($0.taskDescription) == key }?.suspend()
                        self.finish(key: key, result: .failure(CancellationError()))
                    }
                }
            }

            func discard(profileID: String, identityKey: String) async {
                let tasks = await withCheckedContinuation { continuation in
                    allTasks { continuation.resume(returning: $0) }
                }
                for task in tasks {
                    guard let value = task.taskDescription,
                          let descriptor = try? BackgroundTaskDescriptor.decode(value),
                          descriptor.profileID == profileID,
                          descriptor.identityKey == identityKey,
                          let key = backgroundTaskKey(value) else {
                        continue
                    }
                    _ = lock.withLock {
                        discardedKeys.insert(key)
                    }
                    task.cancel()
                    removeStagedLocation(for: key)
                }
            }

            func urlSession(
                _ session: URLSession,
                assetDownloadTask: AVAssetDownloadTask,
                didLoad timeRange: CMTimeRange,
                totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                timeRangeExpectedToLoad: CMTimeRange
            ) {
                guard let key = backgroundTaskKey(assetDownloadTask.taskDescription) else { return }
                reportProgress(
                    key: key,
                    loadedTimeRanges: loadedTimeRanges,
                    timeRangeExpectedToLoad: timeRangeExpectedToLoad
                )
            }

            func urlSession(
                _ session: URLSession,
                aggregateAssetDownloadTask: AVAggregateAssetDownloadTask,
                didLoad timeRange: CMTimeRange,
                totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                timeRangeExpectedToLoad: CMTimeRange,
                for mediaSelection: AVMediaSelection
            ) {
                guard let key = backgroundTaskKey(aggregateAssetDownloadTask.taskDescription) else { return }
                reportProgress(
                    key: key,
                    loadedTimeRanges: loadedTimeRanges,
                    timeRangeExpectedToLoad: timeRangeExpectedToLoad
                )
            }

            private func reportProgress(
                key: String,
                loadedTimeRanges: [NSValue],
                timeRangeExpectedToLoad: CMTimeRange
            ) {
                let expected = timeRangeExpectedToLoad.duration.seconds
                guard expected.isFinite, expected > 0 else { return }
                let loaded = loadedTimeRanges.reduce(0.0) {
                    $0 + $1.timeRangeValue.duration.seconds
                }
                lock.lock()
                guard var transfer = transfers[key] else {
                    lock.unlock()
                    return
                }
                let fraction = min(1, max(0, loaded / expected))
                let bytes = Int64(Double(transfer.estimatedBytes) * fraction)
                let previous = transfer.progressTask
                let callback = transfer.onProgress
                transfer.progressTask = Task {
                    await previous?.value
                    await callback(bytes, transfer.estimatedBytes)
                }
                transfers[key] = transfer
                lock.unlock()
            }

            func urlSession(
                _ session: URLSession,
                aggregateAssetDownloadTask: AVAggregateAssetDownloadTask,
                willDownloadTo location: URL
            ) {
                guard let key = backgroundTaskKey(aggregateAssetDownloadTask.taskDescription) else { return }
                lock.lock()
                if var transfer = transfers[key] {
                    transfer.stagedLocation = location
                    transfers[key] = transfer
                }
                lock.unlock()
                var locations = UserDefaults.standard.dictionary(
                    forKey: stagedLocationsKey
                ) as? [String: String] ?? [:]
                locations[key] = location.path
                UserDefaults.standard.set(locations, forKey: stagedLocationsKey)
            }

            func urlSession(
                _ session: URLSession,
                assetDownloadTask: AVAssetDownloadTask,
                didFinishDownloadingTo location: URL
            ) {
                guard let key = backgroundTaskKey(assetDownloadTask.taskDescription) else { return }
                finalizeDownload(key: key, location: location)
    }

    private func finalizeDownload(key: String, location: URL) {
                guard !lock.withLock({
                    discardedKeys.contains(key)
                }) else {
                    removeStagedLocation(for: key)
                    return
                }
                lock.lock()
                let transfer = transfers[key]
                lock.unlock()
                let destination: URL
                if let transfer {
                    destination = transfer.destination
                } else {
                    guard let descriptor = try? BackgroundTaskDescriptor.decode(key),
                          let resolved = try? descriptor.destinationURL() else {
                        return
                    }
                    destination = resolved
                }
                do {
                    try FileManager.default.createDirectory(
                        at: destination.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.moveItem(
                        at: location,
                        to: destination
                    )
                    let bytes = Self.allocatedSize(of: destination)
                    removeStagedLocation(for: key)
                    finish(key: key, result: .success(max(1, bytes)))
                } catch {
                    removeStagedLocation(for: key)
                    finish(key: key, result: .failure(error))
                }
            }

            func urlSession(
                _ session: URLSession,
                task: URLSessionTask,
                didCompleteWithError error: (any Error)?
            ) {
                guard let key = backgroundTaskKey(task.taskDescription) else { return }
                if lock.withLock({ discardedKeys.remove(key) != nil }) {
                    removeStagedLocation(for: key)
                    finish(key: key, result: .failure(CancellationError()))
                    return
                }
                if let error {
                    finish(key: key, result: .failure(error))
                    return
                }
                lock.lock()
                let stagedLocation = transfers[key]?.stagedLocation
                    ?? persistedStagedLocation(for: key)
                lock.unlock()
                if let stagedLocation {
                    finalizeDownload(key: key, location: stagedLocation)
                }
            }

            func urlSessionDidFinishEvents(
                forBackgroundURLSession session: URLSession
            ) {
                guard let identifier = session.configuration.identifier else { return }
                PlozziOSBackgroundSessionBridge.finishEvents(identifier: identifier)
            }

            private func finish(key: String, result: Result<Int64, Error>) {
                lock.lock()
                guard var transfer = transfers[key] else {
                    completedResults[key] = result
                    lock.unlock()
                    return
                }
                if let continuation = transfer.continuation {
                    let progressTask = transfer.progressTask
                    transfers.removeValue(forKey: key)
                    lock.unlock()
                    Task {
                        await progressTask?.value
                        continuation.resume(with: result)
                    }
                } else {
                    transfer.finalResult = result
                    transfers[key] = transfer
                    lock.unlock()
                }
            }

            private func hasTransfer(_ key: String) -> Bool {
                lock.withLock { transfers[key] != nil }
            }

            private func sessionForCurrentPolicy(
                profileID: String
            ) -> AVAssetDownloadURLSession {
                let activePolicy = lock.withLock {
                    let policy = policies[profileID] ?? .default
                    return SessionPolicy(
                        allowsExpensiveNetwork: policy.allowsExpensiveNetwork,
                        allowsConstrainedNetwork: !policy.pausesOnConstrainedNetwork
                    )
                }
                return session(for: activePolicy)
            }

            private func session(
                for policy: SessionPolicy
            ) -> AVAssetDownloadURLSession {
                lock.lock()
                defer { lock.unlock() }
                if let existing = sessions[policy] {
                    return existing
                }
                let configuration = URLSessionConfiguration.background(
                    withIdentifier: "\(identifier).\(policy.identifierSuffix)"
                )
                #if os(iOS)
                configuration.sessionSendsLaunchEvents = true
                #endif
                configuration.isDiscretionary = false
                configuration.allowsCellularAccess =
                    policy.allowsExpensiveNetwork
                configuration.allowsExpensiveNetworkAccess =
                    policy.allowsExpensiveNetwork
                configuration.allowsConstrainedNetworkAccess =
                    policy.allowsConstrainedNetwork
                let created = AVAssetDownloadURLSession(
                    configuration: configuration,
                    assetDownloadDelegate: self,
                    delegateQueue: nil
                )
                sessions[policy] = created
                return created
            }

            private func allTasks(
                completion: @escaping @Sendable ([URLSessionTask]) -> Void
            ) {
                let activeSessions = SessionPolicy.all.map(session(for:))
                let group = DispatchGroup()
                let resultLock = NSLock()
                var tasks: [URLSessionTask] = []
                for session in activeSessions {
                    group.enter()
                    session.getAllTasks { sessionTasks in
                        resultLock.withLock {
                            tasks.append(contentsOf: sessionTasks)
                        }
                        group.leave()
                    }
                }
                group.notify(queue: .global()) {
                    completion(resultLock.withLock { tasks })
                }
            }

            private func persistedStagedLocation(for key: String) -> URL? {
                guard let locations = UserDefaults.standard.dictionary(
                    forKey: stagedLocationsKey
                ) as? [String: String],
                      let path = locations[key] ?? locations.first(where: {
                          backgroundTaskKey($0.key) == key
                      })?.value else {
                    return nil
                }
                return URL(fileURLWithPath: path)
            }

            private func removeStagedLocation(for key: String) {
                var locations = UserDefaults.standard.dictionary(
                    forKey: stagedLocationsKey
                ) as? [String: String] ?? [:]
                locations = locations.filter { backgroundTaskKey($0.key) != key }
                UserDefaults.standard.set(locations, forKey: stagedLocationsKey)
            }

            private static func allocatedSize(of url: URL) -> Int64 {
                let keys: Set<URLResourceKey> = [
                    .isRegularFileKey,
                    .fileAllocatedSizeKey,
                    .totalFileAllocatedSizeKey
                ]
                guard let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                ) else {
                    return 0
                }
                var total: Int64 = 0
                for case let fileURL as URL in enumerator {
                    let values = try? fileURL.resourceValues(forKeys: keys)
                    guard values?.isRegularFile == true else { continue }
                    total += Int64(
                        values?.totalFileAllocatedSize
                            ?? values?.fileAllocatedSize
                            ?? 0
                    )
                }
                return total
            }

            private static func mediaSelections(
                for asset: AVURLAsset,
                includesAllAudioTracks: Bool,
                includesTextSubtitleTracks: Bool
            ) async throws -> [AVMediaSelection] {
                let preferred = try await asset.load(.preferredMediaSelection)
                guard includesAllAudioTracks || includesTextSubtitleTracks else {
                    return [preferred]
                }
                let all = try await asset.load(.allMediaSelections)
                let audioGroup = try await asset.loadMediaSelectionGroup(
                    for: .audible
                )
                let subtitleGroup = try await asset.loadMediaSelectionGroup(
                    for: .legible
                )
                let preferredAudio = audioGroup.flatMap {
                    preferred.selectedMediaOption(in: $0)
                }
                let filtered = all.filter { selection in
                    if !includesAllAudioTracks,
                       let audioGroup,
                       selection.selectedMediaOption(in: audioGroup) != preferredAudio {
                        return false
                    }
                    if !includesTextSubtitleTracks,
                       let subtitleGroup,
                       selection.selectedMediaOption(in: subtitleGroup) != nil {
                        return false
                    }
                    return true
                }
                return filtered.isEmpty ? [preferred] : filtered
            }
        }
public struct BackgroundTaskDescriptor: Codable {
    let profileID: String
    let identityKey: String
    let localFileName: String

    public init(profileID: String, identityKey: String, localFileName: String) {
        self.profileID = profileID
        self.identityKey = identityKey
        self.localFileName = localFileName
    }

    public func encoded() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self).base64EncodedString()
    }

    public static func canonicalKey(_ value: String) throws -> String {
        // Existing tasks can have different JSON ordering or escaping.
        try decode(value).encoded()
    }

    static func decode(_ value: String) throws -> BackgroundTaskDescriptor {
        guard let data = Data(base64Encoded: value) else {
            throw BackgroundDownloadError.missingTaskIdentity
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func destinationURL() throws -> URL {
        try PlatformDownloadStorageLocator(
            subdirectory: "PlozzDownloads/\(profileID)"
        )
        .pinnedFolderURL(forKey: identityKey)
        .appendingPathComponent(localFileName, isDirectory: false)
    }
}

private func backgroundTaskKey(_ value: String?) -> String? { // l10n:content - Serialized transfer identity, not display text.
    guard let value else { return nil }
    do {
        return try BackgroundTaskDescriptor.canonicalKey(value)
    } catch {
        PlozzLog.networking.error("Background download task has an invalid persisted identity")
        return nil
    }
}

private enum BackgroundDownloadError: LocalizedError {
    case missingSource
    case missingTaskIdentity
    case missingTemporaryFile
    case unexpectedHTTPStatus(Int)
    case incompleteTransfer(expected: Int64, actual: Int64)
    case unavailableRendition

    var errorDescription: String? { // l10n:content — LocalizedError protocol requires resolved text
        let resource: LocalizedStringResource
        switch self {
        case .missingSource:
            resource = "The managed download source is unavailable."
        case .missingTaskIdentity:
            resource = "The background download lost its identity."
        case .missingTemporaryFile:
            resource = "The downloaded file could not be finalized."
        case let .unexpectedHTTPStatus(status):
            resource = "The media server returned HTTP \(status) instead of a media file."
        case let .incompleteTransfer(expected, actual):
            resource = "The download ended after \(actual) of \(expected) bytes."
        case .unavailableRendition:
            resource = "The media server could not create an offline rendition."
        }
        return String(localized: resource) // l10n:content — LocalizedError requires resolved text.
    }
}

private final class BackgroundDownloadCoordinator:
    NSObject,
    URLSessionDownloadDelegate,
    URLSessionTaskDelegate,
    @unchecked Sendable
{
    private struct Transfer {
        let destination: URL
        let onProgress: @Sendable (Int64, Int64) async -> Void
        var continuation: CheckedContinuation<Int64, Error>?
        var finalResult: Result<Int64, Error>?
        var progressTask: Task<Void, Never>?
    }

    private let identifier: String
    private let lock = NSLock()
    private var transfers: [String: Transfer] = [:]
    private var cancelledTaskIDs: Set<String> = []
    private var policies: [String: DownloadNetworkPolicy] = [:]

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(
            withIdentifier: identifier
        )
        #if os(iOS)
        configuration.sessionSendsLaunchEvents = true
        #endif
        configuration.isDiscretionary = false
        configuration.allowsCellularAccess = true
        return OfflineNetworkSession.make(
            configuration: configuration,
            delegate: self,
            delegateQueue: nil
        )
    }()

    init(identifier: String) {
        self.identifier = identifier
        super.init()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard task.originalRequest?.value(forHTTPHeaderField: "X-Silo-Device-Id") != nil else {
            completionHandler(request)
            return
        }
        completionHandler(ManagedDownloadStream.sameOrigin(task.originalRequest?.url, request.url) ? request : nil)
    }

    func activate() {
        _ = session
    }

    func apply(profileID: String, policy: DownloadNetworkPolicy) {
        lock.lock()
        policies[profileID] = policy
        lock.unlock()
    }

    func usesForegroundTransfer(profileID: String) -> Bool {
        #if os(macOS)
        // Mac can stream to disk for the app's lifetime and resume after a relaunch.
        true
        #else
        lock.withLock {
            policies[profileID]?.maximumBytesPerSecond != nil
        }
        #endif
    }

    func policy(profileID: String) -> DownloadNetworkPolicy {
        lock.withLock { policies[profileID] ?? .default }
    }

    func download(
        profileID: String,
        identityKey: String,
        localFileName: String,
        from url: URL,
        headers: [String: String] = [:],
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        let taskID = try BackgroundTaskDescriptor(
            profileID: profileID,
            identityKey: identityKey,
            localFileName: localFileName
        ).encoded()
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                transfers[taskID] = Transfer(
                    destination: destination,
                    onProgress: onProgress,
                    continuation: continuation,
                    progressTask: nil
                )
                cancelledTaskIDs.remove(taskID)
                lock.unlock()

                Task {
                    let tasks = await allTasks()
                    if let existing = tasks.first(where: {
                        backgroundTaskKey($0.taskDescription) == taskID
                    }) as? URLSessionDownloadTask {
                        if hasTransfer(taskID) {
                            existing.resume()
                        }
                        return
                    }

                    guard hasTransfer(taskID) else { return }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        let values = try? destination.resourceValues(
                            forKeys: [.fileSizeKey]
                        )
                        finish(
                            taskID: taskID,
                            result: .success(Int64(values?.fileSize ?? 0))
                        )
                        return
                    }

                    // Older builds persisted URLSession resume blobs containing
                    // token-bearing request URLs. Remove any legacy blob and
                    // always restart managed authenticated downloads with the
                    // freshly resolved URL.
                    try? FileManager.default.removeItem(
                        at: destination.appendingPathExtension("resume")
                    )
                    let policy = lock.withLock {
                        self.policies[profileID] ?? .default
                    }
                    var request = URLRequest(url: url)
                    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
                    request.allowsExpensiveNetworkAccess =
                        policy.allowsExpensiveNetwork
                    request.allowsConstrainedNetworkAccess =
                        !policy.pausesOnConstrainedNetwork
                    let task = session.downloadTask(with: request)
                    task.taskDescription = taskID
                    if hasTransfer(taskID) {
                        task.resume()
                    } else {
                        task.cancel()
                    }
                }
            }
        } onCancel: {
            Task { await self.cancel(taskID: taskID) }
        }
    }

    private func allTasks() async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func cancel(taskID: String) async {
        let tasks = await allTasks()
        guard let task = tasks.first(where: {
            backgroundTaskKey($0.taskDescription) == taskID
        }) as? URLSessionDownloadTask else {
            finish(taskID: taskID, result: .failure(CancellationError()))
            return
        }
        task.suspend()
        finish(taskID: taskID, result: .failure(CancellationError()))
    }

    func discard(profileID: String, identityKey: String) async {
        let tasks = await allTasks()
        for task in tasks {
            guard let value = task.taskDescription,
                  let descriptor = try? BackgroundTaskDescriptor.decode(value),
                  descriptor.profileID == profileID,
                  descriptor.identityKey == identityKey,
                  let key = backgroundTaskKey(value) else {
                continue
            }
            _ = lock.withLock {
                cancelledTaskIDs.insert(key)
            }
            task.cancel()
        }
    }

    private func hasTransfer(_ taskID: String) -> Bool {
        lock.withLock { transfers[taskID] != nil }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let taskID = backgroundTaskKey(downloadTask.taskDescription) else { return }
        lock.lock()
        guard var transfer = transfers[taskID] else {
            lock.unlock()
            return
        }
        let previous = transfer.progressTask
        let callback = transfer.onProgress
        let expected = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : 0
        transfer.progressTask = Task {
            await previous?.value
            await callback(totalBytesWritten, expected)
        }
        transfers[taskID] = transfer
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let taskID = backgroundTaskKey(downloadTask.taskDescription) else { return }
        guard !lock.withLock({
            cancelledTaskIDs.contains(taskID)
        }) else {
            return
        }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse else {
                throw BackgroundDownloadError.missingTemporaryFile
            }
            guard (200...299).contains(response.statusCode) else {
                throw BackgroundDownloadError.unexpectedHTTPStatus(
                    response.statusCode
                )
            }
            let destination = try BackgroundTaskDescriptor
                .decode(taskID)
                .destinationURL()
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
            let values = try destination.resourceValues(forKeys: [.fileSizeKey])
            let bytes = Int64(values.fileSize ?? 0)
            lock.lock()
            if var transfer = transfers[taskID] {
                transfer.finalResult = .success(bytes)
                transfers[taskID] = transfer
            }
            lock.unlock()
        } catch {
            lock.lock()
            if var transfer = transfers[taskID] {
                transfer.finalResult = .failure(error)
                transfers[taskID] = transfer
            }
            lock.unlock()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let taskID = backgroundTaskKey(task.taskDescription) else { return }
        if lock.withLock({ cancelledTaskIDs.remove(taskID) != nil }) {
            finish(taskID: taskID, result: .failure(CancellationError()))
            return
        }
        if let error {
            let result: Result<Int64, Error> = (error as NSError).code == NSURLErrorCancelled
                ? .failure(CancellationError())
                : .failure(error)
            finish(taskID: taskID, result: result)
            return
        }

        lock.lock()
        let result = transfers[taskID]?.finalResult
        lock.unlock()
        finish(
            taskID: taskID,
            result: result ?? .failure(BackgroundDownloadError.missingTemporaryFile)
        )
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        PlozziOSBackgroundSessionBridge.finishEvents(identifier: identifier)
    }

    private func finish(taskID: String, result: Result<Int64, Error>) {
        lock.lock()
        guard var transfer = transfers.removeValue(forKey: taskID) else {
            lock.unlock()
            return
        }
        let continuation = transfer.continuation
        let progressTask = transfer.progressTask
        transfer.continuation = nil
        cancelledTaskIDs.remove(taskID)
        lock.unlock()
        Task {
            await progressTask?.value
            continuation?.resume(with: result)
        }
    }

}

private actor ForegroundManagedDownloadCoordinator {
    static let shared = ForegroundManagedDownloadCoordinator()

    private struct Validator: Codable {
        var eTag: String?
        var lastModified: String?

        var ifRangeValue: String? {
            if let eTag, eTag.hasPrefix("\""), eTag.hasSuffix("\"") { return eTag }
            return lastModified
        }
    }

    private var limiters: [String: ManagedDownloadRateLimiter] = [:]

    func apply(profileID: String, policy: DownloadNetworkPolicy) async {
        let limiter = limiter(for: profileID)
        await limiter.update(
            maximumBytesPerSecond: policy.maximumBytesPerSecond
        )
    }

    func download(
        profileID: String,
        policy: DownloadNetworkPolicy,
        from url: URL,
        headers: [String: String] = [:],
        expectedBytes: Int64?,
        original: Bool,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64) async -> Void
    ) async throws -> Int64 {
        let limiter = limiter(for: profileID)
        await limiter.update(
            maximumBytesPerSecond: policy.maximumBytesPerSecond
        )
        let fileManager = FileManager.default
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let metadataURL = destination.appendingPathExtension("source")
        let existingSize = ((try? destination.resourceValues(
            forKeys: [.fileSizeKey]
        ).fileSize).map(Int64.init)) ?? 0
        let existingValidator: Validator?
        if let data = try? Data(contentsOf: metadataURL) {
            existingValidator = try? JSONDecoder().decode(
                Validator.self,
                from: data
            )
        } else {
            existingValidator = nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.allowsExpensiveNetworkAccess = policy.allowsExpensiveNetwork
        request.allowsConstrainedNetworkAccess =
            !policy.pausesOnConstrainedNetwork
        let canResume = existingSize > 0 && existingValidator?.ifRangeValue != nil
            && (expectedBytes.map { existingSize < $0 } ?? true)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if canResume {
            request.setValue(
                "bytes=\(existingSize)-",
                forHTTPHeaderField: "Range"
            )
            if let ifRange = existingValidator?.ifRangeValue {
                request.setValue(ifRange, forHTTPHeaderField: "If-Range")
            }
        }

        try OfflineMode.shared.requireNetworkAccess()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let delegate = ManagedDownloadStream(origin: url)
        let client = OfflineNetworkSession.make(configuration: configuration, delegate: delegate)
        defer { delegate.stop(client) }
        let task = client.dataTask(with: request)
        var stream = delegate.stream.makeAsyncIterator()
        task.resume()
        let first = try await stream.next()
        try Task.checkCancellation()
        guard case .response(let header) = first, let response = header as? HTTPURLResponse else {
            throw BackgroundDownloadError.missingTemporaryFile
        }
        guard response.statusCode == 200 || response.statusCode == 206 else {
            if response.statusCode == 416, canResume { try fileManager.removeItem(at: metadataURL) }
            throw BackgroundDownloadError.unexpectedHTTPStatus(
                response.statusCode
            )
        }

        let validator = Validator(
            eTag: response.value(forHTTPHeaderField: "ETag"),
            lastModified: response.value(forHTTPHeaderField: "Last-Modified")
        )
        let isResume = response.statusCode == 206
        let offset = isResume ? existingSize : 0
        if isResume {
            guard canResume, validator.ifRangeValue == existingValidator?.ifRangeValue,
                  let range = response.value(forHTTPHeaderField: "Content-Range"),
                  let total = Int64(range.split(separator: "/").last ?? ""), total > offset,
                  range == "bytes \(offset)-\(total - 1)/\(total)",
                  response.expectedContentLength == total - offset else {
                try fileManager.removeItem(at: metadataURL)
                throw MediaDownloadError.cannotOpenSource
            }
        }
        let expectedTotal = Self.expectedTotal(response: response, offset: offset) ?? expectedBytes
        #if os(macOS)
        if original {
            guard let mime = response.mimeType, expectedTotal != nil,
                  mime.hasPrefix("video/") || mime == "application/octet-stream" || mime == "application/x-matroska"
            else { throw MediaDownloadError.cannotOpenSource }
        }
        #endif
        guard response.mimeType?.hasPrefix("text/") != true, response.mimeType != "application/json",
              expectedBytes == nil || expectedBytes == expectedTotal else { throw MediaDownloadError.cannotOpenSource }
        if !isResume, fileManager.fileExists(atPath: destination.path) {
            try Data().write(to: destination, options: .atomic)
        } else if !fileManager.fileExists(atPath: destination.path) {
            guard fileManager.createFile(atPath: destination.path, contents: nil) else {
                throw MediaDownloadError.destinationUnavailable
            }
        }

        try JSONEncoder().encode(validator).write(
            to: metadataURL,
            options: .atomic
        )

        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        try handle.seekToEnd()

        var written = offset
        var lastUpdate: ContinuousClock.Instant?
        while let event = try await stream.next() {
            try Task.checkCancellation()
            guard case .body(let data) = event else { throw MediaDownloadError.cannotOpenSource }
            var remaining = data
            while !remaining.isEmpty {
                let chunk = remaining.prefix(64 * 1_024)
                try await limiter.waitToTransfer(byteCount: chunk.count)
                try Task.checkCancellation()
                try handle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                remaining = remaining.dropFirst(chunk.count)
                let now = ContinuousClock.now
                if lastUpdate.map({ $0.duration(to: now) >= .milliseconds(200) }) ?? true {
                    lastUpdate = now
                    await onProgress(written, expectedTotal ?? 0)
                }
            }
            delegate.consumed(data.count, task: task, session: client)
        }
        try Task.checkCancellation()
        try handle.synchronize()
        guard written > 0 else { throw MediaDownloadError.cannotOpenSource }
        if let expectedTotal, written != expectedTotal {
            throw BackgroundDownloadError.incompleteTransfer(
                expected: expectedTotal,
                actual: written
            )
        }
        await onProgress(written, expectedTotal ?? written)
        try? fileManager.removeItem(at: metadataURL)
        return written
    }

    private func limiter(for profileID: String) -> ManagedDownloadRateLimiter {
        if let existing = limiters[profileID] {
            return existing
        }
        let created = ManagedDownloadRateLimiter()
        limiters[profileID] = created
        return created
    }

    private static func expectedTotal(
        response: HTTPURLResponse,
        offset: Int64
    ) -> Int64? {
        if let contentRange = response.value(
            forHTTPHeaderField: "Content-Range"
        ),
           let totalText = contentRange.split(separator: "/").last,
           let total = Int64(totalText) {
            return total
        }
        let length = response.expectedContentLength
        return length > 0 ? offset + length : nil
    }
}

private typealias ManagedDownloadRateLimiter = TransportCursorDownloadEngine.DownloadRateLimiter
#endif
