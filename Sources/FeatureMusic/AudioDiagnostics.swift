#if canImport(AVFoundation)
import Foundation
import AVFoundation

/// tvOS rejects writes to the Documents directory, so keep the diagnostic log in Caches.
@MainActor
public final class AudioDiagnostics {
    public static let shared = AudioDiagnostics()

    public struct Entry: Identifiable, Sendable {
        public let id = UUID()
        public let time: Date
        public let category: String
        public let message: String   // l10n:content — diagnostic log text, never shown as UI copy
    }

    public private(set) var entries: [Entry] = []
    private let maxEntries = 300

    private let fileURL: URL?
    private let stamp: DateFormatter

    private init() {
        stamp = DateFormatter()
        stamp.dateFormat = "HH:mm:ss.SSS"
        stamp.locale = Locale(identifier: "en_US_POSIX")

        let docs = try? FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        fileURL = docs?.appendingPathComponent("audio-diagnostics.log")

        if let fileURL,
           let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int, size > 512 * 1024 {
            try? FileManager.default.removeItem(at: fileURL)
        }

        let launch = ISO8601DateFormatter().string(from: Date())
        log("session", "════════ launch \(launch) ════════")
    }

    public func log(_ category: String, _ message: String) {   // l10n:content — diagnostic log text, never shown as UI copy
        let now = Date()
        let entry = Entry(time: now, category: category, message: message)
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        append(line: "\(stamp.string(from: now)) [\(category)] \(message)")
    }

    private func append(line: String) {
        guard let fileURL else { return }
        let data = Data((line + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    #if !os(macOS)
    public func currentRouteDescription() -> String {   // l10n:content — audio route diagnostic
        let session = AVAudioSession.sharedInstance()
        let route = session.currentRoute
        let outs = route.outputs.isEmpty
            ? "<no outputs>"
            : route.outputs
                .map { "\($0.portType.rawValue):\"\($0.portName)\"" }
                .joined(separator: " + ")
        return "\(outs) @\(Int(session.sampleRate))Hz/\(session.outputNumberOfChannels)ch"
    }
    #endif
}
#endif
