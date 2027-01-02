import CoreModels
import SwiftUI

package extension View {
    func refreshHomeAfterShareChanges(
        _ model: HomeViewModel, isFrontmost: Bool, isTrailerPlaying: Bool,
        onPollShares: @escaping () -> Void
    ) -> some View {
        background {
            let shares = model.shareAccountIDs
            if !shares.isEmpty {
                HomeShareScanRefreshObserver(
                    shareIDs: shares, onRefresh: { Task { await model.load(showLoadingState: false) } },
                    isTrailerPlaying: isTrailerPlaying, isFrontmost: isFrontmost,
                    onPollShares: onPollShares, navigationActivity: model.navigationActivity
                )
                .id(ObjectIdentifier(model))
            }
        }
    }
}

struct HomeShareScanRefreshObserver: View {
    let shareIDs: Set<String>
    let onRefresh: () -> Void
    let isTrailerPlaying: Bool
    let isFrontmost: Bool
    let onPollShares: () -> Void
    var pollInterval: Duration = .seconds(120)
    let navigationActivity: HomeNavigationActivity

    @Environment(ShareScanStatusModel.self) private var status: ShareScanStatusModel?
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingChange: Date?
    @State private var nextPollAt: ContinuousClock.Instant?

    var body: some View {
        let active = isFrontmost && scenePhase == .active
        let changes = shareIDs.compactMap { status?.byShare[$0]?.lastChangeAt }
        let polling = active && shareIDs.contains { status?.byShare[$0] != nil }
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: changes.max()) { old, new in
                if let new, new > (old ?? .distantPast) { pendingChange = new }
            }
            .task(id: active && !isTrailerPlaying ? pendingChange : nil) {
                guard active, !isTrailerPlaying, let pendingChange else { return }
                do { try await navigationActivity.waitUntilSettled() } catch { return }
                guard !Task.isCancelled, self.pendingChange == pendingChange else { return }
                self.pendingChange = nil
                onRefresh()
            }
            .task(id: polling) {
                guard polling else { return }
                while !Task.isCancelled {
                    let deadline = nextPollAt ?? .now.advanced(by: pollInterval)
                    nextPollAt = deadline
                    do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                    guard !Task.isCancelled else { return }
                    nextPollAt = .now.advanced(by: pollInterval)
                    onPollShares()
                }
            }
            .accessibilityHidden(true)
    }
}
