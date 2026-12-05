import CoreModels
import SwiftUI

private struct VideoActionDelivery: ViewModifier {
    @Environment(\.scenePhase) private var phase
    let profile: String
    let ready: () -> Bool
    let receive: (MediaDeepLink) -> Void

    private struct State: Equatable {
        let profile: String
        let eligible: Bool
        let pending: UUID?
    }

    func body(content: Content) -> some View {
        let inbox = VideoActionInbox.shared
        let pending = inbox.pendingID
        content.onChange(of: State(profile: profile, eligible: pending != nil && phase == .active && ready(), pending: pending),
                         initial: true) { _, state in
            inbox.bind(to: state.profile)
            if state.eligible, let id = state.pending, let link = inbox.take(id, for: state.profile) {
                receive(link)
            }
        }
    }
}

public extension View {
    func receiveVideoActions(profile: String, ready: @autoclosure @escaping () -> Bool,
                             receive: @escaping (MediaDeepLink) -> Void) -> some View {
        modifier(VideoActionDelivery(profile: profile, ready: ready, receive: receive))
    }
}
