#if canImport(SwiftUI)
import CoreNetworking
import Foundation
import SwiftUI

public struct TimedLayout: Layout {
    private let name: String

    public init(_ name: String) { self.name = name }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let start = DispatchTime.now().uptimeNanoseconds
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        LayoutTimings.shared.record(
            name, nanos: DispatchTime.now().uptimeNanoseconds &- start
        )
        return size
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let start = DispatchTime.now().uptimeNanoseconds
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: proposal)
        }
        LayoutTimings.shared.record(
            name, nanos: DispatchTime.now().uptimeNanoseconds &- start
        )
    }
}

public final class LayoutTimings: @unchecked Sendable {
    public static let shared = LayoutTimings()

    private let lock = NSLock()
    private var totals: [String: UInt64] = [:]
    private var counts: [String: Int] = [:]
    private var lastEmit = DispatchTime.now().uptimeNanoseconds

    private init() {}

    func record(_ name: String, nanos: UInt64) {
        lock.lock()
        totals[name, default: 0] &+= nanos
        counts[name, default: 0] += 1
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastEmit >= 1_000_000_000, !totals.isEmpty else {
            lock.unlock()
            return
        }
        let snapshot = totals.map { key, value in
            "\(key)=\(value / 1_000_000)ms/\(counts[key] ?? 0)"
        }
        .sorted()
        totals.removeAll(keepingCapacity: true)
        counts.removeAll(keepingCapacity: true)
        lastEmit = now
        lock.unlock()
        PlozzLog.boot("PLZLAYOUT " + snapshot.joined(separator: " "))
    }
}

public extension View {
    @ViewBuilder
    func timedLayout(_ name: String) -> some View {
        if MainThreadStallProbe.printsChanges {
            TimedLayout(name) { self }
        } else {
            self
        }
    }
}
#endif
