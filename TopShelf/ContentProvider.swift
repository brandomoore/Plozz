import TVServices
#if DEBUG
import CryptoKit
import OSLog
#endif

/// Supplies content for the tvOS Top Shelf — the banner shown above the app
/// grid when Plozz is in the top row of the Home screen.
///
/// Resolves the current Apple TV user's saved selection on every request.
/// Neither Plozz Home nor a provider session needs to be running.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(
        completionHandler: @escaping (TVTopShelfContent?) -> Void
    ) {
        let response = TopShelfContentBuilder.read()
        completionHandler(response.content)
        #if DEBUG
        record(response)
        #endif
    }

    #if DEBUG
    private func record(_ response: TopShelfContentBuilder.Response) {
        let log = Logger(subsystem: "com.plozz.app", category: "top-shelf")
        let uid = geteuid()
        let tag = response.authorizationID.map {
            SHA256.hash(data: Data($0.uuidString.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        } ?? "-"
        let event = "uid=\(uid) pid=\(ProcessInfo.processInfo.processIdentifier) result=\(response.status.rawValue) selection=\(tag)"
        log.notice("Extension response: \(event, privacy: .public)")
        guard let directory = response.directory else { return }
        // Keep only the last response per process user. A reader must never create
        // or modify a display grant, even when tvOS asks for an unpublished shelf.
        do {
            try Data(event.utf8).write(to: directory.appendingPathComponent("topshelf-last-response-\(uid)"), options: .atomic)
        } catch {
            log.error("Could not save the Top Shelf extension response diagnostic.")
        }
    }
    #endif
}
