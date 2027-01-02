import CoreModels
import MediaTransportCore
@testable import ProviderShare
import UIKit

private actor ScanListings {
    private(set) var completed = 0
    private var catalog: ShareCatalogStore?

    func startCatalog() -> ShareCatalogStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("navigation-catalog")
        if FileManager.default.fileExists(atPath: directory.path) {
            do { try FileManager.default.removeItem(at: directory) }
            catch { fatalError("Cannot reset scan fixture: \(error)") }
        }
        let store = ShareCatalogStore(accountKey: "scan", directory: directory)
        catalog = store
        return store
    }

    func progress() async -> (Int, Int) {
        let assets = await catalog?.assetDiscoveryStats(newerThan: 0).total ?? 0
        return (completed, assets)
    }

    #if targetEnvironment(simulator)
    private let budget: Double = {
        guard let ms = Double(ProcessInfo.processInfo.environment["PLOZZ_SCAN_WORK_MS"] ?? "0"),
              (0...20).contains(ms) else { preconditionFailure("Invalid simulator scan budget") }
        return ms / 1000
    }()
    #endif

    func list(_ path: String) async throws -> [RemoteFileEntry] {
        try await Task.sleep(for: .milliseconds(60))
        completed += 1
        if path.isEmpty {
            return try (0..<30_000).map {
                try RemoteFileEntry(relativePath: "Folder \($0)", kind: .directory, modifiedAt: .distantPast)
            }
        }
        #if targetEnvironment(simulator)
        // Model a slower serial parser without delaying timers or freezing the UI thread.
        let deadline = CACurrentMediaTime() + budget
        while CACurrentMediaTime() < deadline {
            _ = ShareMediaParser.parseMovie(stem: "\(path) Film (2000)", parentFolder: path)
        }
        #endif
        return try (0..<6).map {
            try RemoteFileEntry(relativePath: "\(path)/\(path) Film \($0) (2000).mkv", kind: .file, size: 1024, modifiedAt: .distantPast)
        }
    }
}

@MainActor
final class ScanNavigationProbe: NSObject, UIGestureRecognizerDelegate {
    static let shared = ScanNavigationProbe()
    private var output: FileHandle?
    private var pending: Double?
    private var changed: Double?

    func run() async {
        guard let arm = ProcessInfo.processInfo.environment["PLOZZ_SCAN_ARM"], output == nil else { return }
        precondition(["idle", "scan", "control"].contains(arm))
        let file = URL.cachesDirectory.appendingPathComponent("navigation-\(arm).txt")
        do {
            try Data().write(to: file)
            output = try FileHandle(forWritingTo: file)
        } catch { fatalError("Cannot open navigation trace: \(error)") }
        let observer = UITapGestureRecognizer()
        observer.allowedPressTypes = [UIPress.PressType.leftArrow, .rightArrow, .upArrow, .downArrow].map {
            NSNumber(value: $0.rawValue)
        }
        observer.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(moved), name: UIFocusSystem.didUpdateNotification, object: nil)
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        defer {
            link.invalidate()
            observer.view?.removeGestureRecognizer(observer)
            NotificationCenter.default.removeObserver(self)
        }
        let listings = ScanListings()
        let scan = Task.detached(priority: .utility) {
            guard arm == "scan" else { return }
            let store = await listings.startCatalog()
            let scanner = ShareScanner(store: store, libraryConfiguration: .init(name: "Movies", contentType: .movies)) {
                .init(list: { try await listings.list($0) }, close: {})
            }
            let result = await scanner.scan()
            await self.record("end \(result)")
        }
        defer { scan.cancel() }
        while !Task.isCancelled {
            if let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow, observer.view !== window {
                window.addGestureRecognizer(observer)
            }
            let (completed, assets) = await listings.progress()
            record("load \(CACurrentMediaTime()) \(completed) \(assets)")
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
    }

    func boundaryReport(_ result: String) {
        guard output != nil else { return }
        record("boundary \(CACurrentMediaTime()) \(result)")
    }

    private func record(_ line: String) {
        do { try output?.write(contentsOf: Data((line + "\n").utf8)) }
        catch { fatalError("Cannot write navigation trace: \(error)") }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        guard press.phase == .began else { return false }
        let now = CACurrentMediaTime()
        record("input \(now) \(press.timestamp) \(press.type.rawValue)")
        pending = now
        return false
    }

    @objc private func moved(_ notification: Notification) {
        guard let pending, let context = notification.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext,
              context.nextFocusedItem != nil, context.previouslyFocusedItem !== context.nextFocusedItem else { return }
        record("focus \(CACurrentMediaTime()) \(pending) \(context.focusHeading.rawValue)")
        changed = pending
        self.pending = nil
    }

    @objc private func tick() {
        if let changed {
            record("callback \(CACurrentMediaTime()) \(changed)")
            self.changed = nil
        }
    }
}
