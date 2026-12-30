import CoreNetworking
import CoreModels
import Foundation
import Observation
import SwiftUI

/// A NavigationStack push can move focus to Play without calling `onDisappear` on the covered page.
/// Track child visibility so the page doesn't mistake this for an Up press.
@MainActor
@Observable
public final class DetailStackDepth {
    private var pages: [UUID] = []
    public var depth: Int { pages.count }

    public init() {}

    public func pageAppeared(_ page: UUID) {
        guard !pages.contains(page) else { return }
        pages.append(page)
        HandoffDiagnostics.emit("detail APPEAR page=\(page.uuidString.prefix(8)) depth=\(depth)")
        note("appeared")
    }

    public func pageDismissed(_ page: UUID) {
        guard let index = pages.firstIndex(of: page) else { return }
        pages.remove(at: index)
        HandoffDiagnostics.emit("detail DISAPPEAR page=\(page.uuidString.prefix(8)) depth=\(depth)")
        note("dismissed")
    }

    public func pagesCovering(_ page: UUID) -> Int {
        guard let index = pages.firstIndex(of: page) else { return 0 }
        return pages.count - index - 1
    }

    public func isTopPage(_ page: UUID) -> Bool { pages.last == page }

    private var transitions = 0
    private var lastNote = ContinuousClock.now
    private var warnedRunaway = false

    private func note(_ event: String) {  // l10n:content — developer-facing diagnostic
        transitions += 1
        if depth > 8, !warnedRunaway {
            warnedRunaway = true
            PlozzLog.boot("DetailStackDepth RUNAWAY depth=\(depth) transitions=\(transitions)")
        }
        let now = ContinuousClock.now
        guard lastNote.duration(to: now) >= .seconds(1) else { return }
        lastNote = now
        PlozzLog.boot(
            "DetailStackDepth \(event) depth=\(depth) transitions=\(transitions)"
        )
    }
}
