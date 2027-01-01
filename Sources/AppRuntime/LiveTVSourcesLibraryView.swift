#if canImport(SwiftUI)
import CoreUI
import SwiftUI

public struct LiveTVSourcesScanView<Content: View>: View {
    private let runtime: LiveTVSourcesRuntime
    private let content: () -> Content
    #if os(tvOS)
    @SettingsPageDismiss private var dismissPage
    #else
    @Environment(\.dismiss) private var dismissPage
    #endif

    public init(runtime: LiveTVSourcesRuntime, @ViewBuilder content: @escaping () -> Content) {
        self.runtime = runtime
        self.content = content
    }

    public var body: some View {
        Group {
            if !runtime.isCurrent {
                ContentUnavailableView {
                    Label("Profile access changed", systemImage: "lock")
                } description: {
                    Text("Reopen Sources to continue.")
                } actions: {
                    Button("Back", systemImage: "chevron.left") { dismissPage() }
                        .plozzActionButton(role: .secondary)
                }
            } else if runtime.scanBinding.issue != nil {
                ContentUnavailableView {
                    Label("Channel checks unavailable", systemImage: "checkmark.circle")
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
        .onAppear {
            guard runtime.isCurrent else { return }
            runtime.scanBinding.ensureBound(
                configuration: runtime.catalog.imports.configuration,
                channels: runtime.catalog.catalog.channels
            )
        }
        .onChange(of: runtime.catalog.isLoading) { _, isLoading in
            guard !isLoading, runtime.isCurrent else { return }
            runtime.scanBinding.ensureBound(
                configuration: runtime.catalog.imports.configuration,
                channels: runtime.catalog.catalog.channels
            )
        }
    }
}
#endif
