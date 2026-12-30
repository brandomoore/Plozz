#if canImport(SwiftUI)
import CoreUI
import SwiftUI

public struct LiveTVSourcesScanView<Content: View>: View {
    private let runtime: LiveTVSourcesRuntime
    private let content: () -> Content

    public init(runtime: LiveTVSourcesRuntime, @ViewBuilder content: @escaping () -> Content) {
        self.runtime = runtime
        self.content = content
    }

    public var body: some View {
        if !runtime.isCurrent {
            ContentUnavailableView(
                "Profile access changed", systemImage: "lock",
                description: Text("Reopen Sources to continue.")
            )
        } else if runtime.scanBinding.issue != nil {
            ContentUnavailableView {
                Label("Channel checks unavailable", systemImage: "checkmark.magnifyingglass")
            } description: {
                Text("Your channel preferences are unchanged.")
            } actions: {
                Button("Retry", systemImage: "arrow.clockwise", action: runtime.scanBinding.retry)
                    .plozzActionButton(role: .secondary)
            }
        } else {
            content()
        }
    }
}
#endif
