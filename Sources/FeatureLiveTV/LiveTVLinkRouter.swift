#if os(tvOS) || os(iOS)
import CoreNetworking
import FeatureLiveTVCore
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
public final class LiveTVLinkRouter {
    public static let shared = LiveTVLinkRouter()

    public struct Delivery: Equatable, Sendable {
        public let id: Int
        public let link: LiveTVLink
        let at: Date
    }

    public private(set) var delivery: Delivery?
    private var nextID = 0
    private var openedID = -1
    private var claimedID = -1
    static let lifetime: TimeInterval = 120

    private init() {}

    @discardableResult
    public func handle(url: URL) -> Bool {
        guard url.scheme?.lowercased() == LiveTVLink.scheme, url.host?.lowercased() == LiveTVLink.host else { return false }
        guard let link = LiveTVLink(url: url) else {
            PlozzLog.app.info("LIVE_TV event=link result=ignored:unrecognised")
            return true
        }
        deliver(link)
        return true
    }

    public func deliver(_ link: LiveTVLink) {
        nextID += 1
        delivery = Delivery(id: nextID, link: link, at: Date())
        PlozzLog.app.info("LIVE_TV event=link action=\(link.logName) result=received")
    }

    func claimOpen(_ delivery: Delivery) -> Bool {
        guard delivery.id > openedID, isFresh(delivery) else { return false }
        openedID = delivery.id
        return true
    }

    func claim(_ delivery: Delivery) -> Bool {
        guard delivery.id > claimedID, isFresh(delivery) else { return false }
        claimedID = delivery.id
        return true
    }

    private func isFresh(_ delivery: Delivery) -> Bool {
        Date().timeIntervalSince(delivery.at) < Self.lifetime
    }

    static func logSnapshotFailure() {
        PlozzLog.app.error("LIVE_TV event=siriSnapshot result=failed")
    }

    static func log(_ link: LiveTVLink, _ result: String) {
        PlozzLog.app.info("LIVE_TV event=link action=\(link.logName) result=\(result)")
    }
}

struct LiveTVLinkReceiver<Readiness: Equatable>: ViewModifier {
    enum Outcome { case done, refused(String), retry }

    let readiness: Readiness
    let perform: (LiveTVLink) -> Outcome
    private let router = LiveTVLinkRouter.shared
    @State private var pending: LiveTVLinkRouter.Delivery?

    func body(content: Content) -> some View {
        content
            .onChange(of: router.delivery, initial: true) { _, delivery in
                guard let delivery, router.claim(delivery) else { return }
                pending = delivery
                attempt()
            }
            .onChange(of: readiness) { _, _ in attempt() }
    }

    private func attempt() {
        guard let delivery = pending else { return }
        guard Date().timeIntervalSince(delivery.at) < LiveTVLinkRouter.lifetime else {
            pending = nil
            LiveTVLinkRouter.log(delivery.link, "ignored:expired")
            return
        }
        switch perform(delivery.link) {
        case .done:
            pending = nil
            LiveTVLinkRouter.log(delivery.link, "ok")
        case let .refused(reason):
            pending = nil
            LiveTVLinkRouter.log(delivery.link, "ignored:\(reason)")
        case .retry:
            break
        }
    }
}

public struct LiveTVLinkOpenRouter: View {
    let open: () -> Bool
    private let router = LiveTVLinkRouter.shared

    public init(open: @escaping () -> Bool) { self.open = open }

    public var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: router.delivery, initial: true) { _, delivery in
                guard let delivery, router.claimOpen(delivery) else { return }
                if !open() { LiveTVLinkRouter.log(delivery.link, "ignored:live-tv-unavailable") }
            }
    }
}
#endif
