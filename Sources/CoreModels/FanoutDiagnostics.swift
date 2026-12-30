import Foundation
#if canImport(OSLog)
import OSLog
#endif

public enum FanoutDiagnostics {
    private static let gate = Gate()

    public static var isEnabled: Bool { gate.isEnabled }

    public static func setEnabled(_ enabled: Bool) { gate.setEnabled(enabled) }

    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "fanout")
    #endif

    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["PLZXFAN_STDOUT"] == "1"

    public static func emit(_ line: String) {
        guard gate.isEnabled else { return }
        #if canImport(OSLog)
        logger.notice("PLZXFAN \(line, privacy: .public)")
        #endif
        if mirrorsStandardOut {
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZXFAN " + line + "\n").utf8))
        }
    }

    // MARK: - Pure line builders (testable, no OSLog dependency)

    public static func indexStateLine(_ snapshot: IdentityIndexSnapshot, phase: String) -> String {  // l10n:content — developer-facing diagnostic
        let accountIDs = snapshot.indexedAccountIDs.sorted()
        return "\(phase): identities=\(snapshot.identityCount) "
            + "crossServer=\(snapshot.crossServerIdentityCount) "
            + "accounts=\(accountIDs.count) accountIDs=\(accountIDs)"
    }

    public static func stopLine(  // l10n:content — developer-facing diagnostic
        title: String,  // l10n:content — developer-facing diagnostic
        kind: MediaItemKind,
        itemID: String,
        originAccountID: String?,
        identities: [MediaIdentity],
        indexUnion: [MediaSourceRef],
        mutationTargets: [WatchMutationTarget]?,
        played: Bool?,
        resumePosition: TimeInterval?,
        watchedPercent: Double,
        phase: String = "stop"
    ) -> String {
        let identityDesc = identities.isEmpty ? "none" : "[\(identities.map(describe).joined(separator: ", "))]"
        let unionDesc = describeSources(indexUnion)
        let mutationDesc: String
        if let targets = mutationTargets {
            mutationDesc = "targets=\(targets.count) \(describeTargets(targets)) "
                + "played=\(played.map(String.init(describing:)) ?? "nil") "
                + "resume=\(resumePosition.map { String(format: "%.0f", $0) } ?? "nil")"
        } else {
            mutationDesc = "mutation=nil (nothing to converge — no targets or barely started)"
        }
        return "\(phase): item=\"\(title)\" kind=\(kind) id=\(itemID) origin=\(originAccountID ?? "nil") "
            + "watched=\(String(format: "%.1f", watchedPercent))% "
            + "identity=\(identityDesc) "
            + "indexUnion=\(indexUnion.count) \(unionDesc) | \(mutationDesc)"
    }

    public static func drainHeaderLine(  // l10n:content — developer-facing diagnostic
        canonicalMediaID: String,
        played: Bool?,
        resumePosition: TimeInterval?,
        clearResume: Bool,
        targets: [WatchMutationTarget],
        expansionPending: Bool
    ) -> String {
        "drain: canonical=\(canonicalMediaID) "
            + "played=\(played.map(String.init(describing:)) ?? "nil") "
            + "resume=\(resumePosition.map { String(format: "%.0f", $0) } ?? "nil") "
            + "clearResume=\(clearResume) targets=\(targets.count) \(describeTargets(targets)) "
            + "expansionPending=\(expansionPending)"
    }

    public static func drainTargetLine(_ target: WatchMutationTarget, outcome: String) -> String {  // l10n:content — developer-facing diagnostic
        "drain.target acct=\(target.accountID) item=\(target.itemID) "
            + "kind=\(target.providerKind?.rawValue ?? "?") -> \(outcome)"
    }

    public static func drainDoneLine(  // l10n:content — developer-facing diagnostic
        canonicalMediaID: String,
        remainingTargets: Int,
        fullyApplied: Bool,
        traktPending: Bool,
        simklPending: Bool = false,
        anilistPending: Bool = false,
        malPending: Bool = false
    ) -> String {
        "drain.done canonical=\(canonicalMediaID) remainingTargets=\(remainingTargets) "
            + "fullyApplied=\(fullyApplied) trakt=\(traktPending ? "pending" : "done") "
            + "simkl=\(simklPending ? "pending" : "done") "
            + "anilist=\(anilistPending ? "pending" : "done") "
            + "mal=\(malPending ? "pending" : "done")"
    }

    public static func scrobbleLine(tracker: String, item: MediaItem, outcome: String) -> String {  // l10n:content — developer-facing diagnostic
        let se = item.kind == .episode
            ? " s\(item.seasonNumber.map(String.init) ?? "?")e\(item.episodeNumber.map(String.init) ?? "?")"
            : ""
        let ids = item.providerIDs.isEmpty
            ? "[]"
            : "[" + item.providerIDs
                .map { "\($0.key.lowercased()):\($0.value)" }
                .sorted()
                .joined(separator: ",") + "]"
        return "scrobble.\(tracker) title=\"\(item.title)\" kind=\(item.kind)\(se) ids=\(ids) -> \(outcome)"
    }

    // MARK: - Formatting helpers

    static func describe(_ identity: MediaIdentity) -> String {
        switch identity {
        case let .external(source, value): return "\(source):\(value)"
        case let .title(normalizedTitle, year, kind):
            return "title:\(normalizedTitle):\(year.map(String.init) ?? "?"):\(kind)"
        case let .sameItemID(id): return "itemID:\(id)"
        }
    }

    static func describeSources(_ sources: [MediaSourceRef]) -> String {
        guard !sources.isEmpty else { return "[]" }
        return "[" + sources.map { "\($0.accountID):\($0.itemID):\($0.providerKind?.rawValue ?? "?")" }
            .joined(separator: ", ") + "]"
    }

    static func describeTargets(_ targets: [WatchMutationTarget]) -> String {
        guard !targets.isEmpty else { return "[]" }
        return "[" + targets.map { "\($0.accountID):\($0.itemID):\($0.providerKind?.rawValue ?? "?")" }
            .joined(separator: ", ") + "]"
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var enabled = ProcessInfo.processInfo.environment["PLZXFAN_STDOUT"] == "1"
        var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
        func setEnabled(_ value: Bool) { lock.lock(); enabled = value; lock.unlock() }
    }
}
