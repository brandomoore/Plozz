#if canImport(SwiftUI) && canImport(UIKit)
import CoreModels
import CoreNetworking
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
public final class ExternalMediaOpening {
    public var failed = false
    private var generation = UUID()
    private let openURL: @MainActor (URL, [UIApplication.OpenExternalURLOptionsKey: Any]) async -> Bool

    public convenience init() {
        self.init(systemOpen: { await UIApplication.shared.open($0, options: $1) })
    }

    public convenience init(openURL: @escaping @MainActor (URL) async -> Bool) {
        self.init(systemOpen: { url, _ in await openURL(url) })
    }

    init(systemOpen: @escaping @MainActor (URL, [UIApplication.OpenExternalURLOptionsKey: Any]) async -> Bool) {
        openURL = systemOpen
    }

    public func cancel() {
        generation = UUID()
        failed = false
    }

    public func open(
        _ item: MediaItem, provider: any MediaProvider,
        isAuthorized: @escaping @MainActor () -> Bool = { true }
    ) async {
        let current = UUID()
        generation = current
        failed = false
        guard !Task.isCancelled, isAuthorized() else { return }
        do {
            let link = try await provider.externalMediaLink(
                for: item.id,
                mediaSourceID: item.externalSourceVersion?.playbackMediaSourceID ?? item.selectedVersionID
            )
            guard generation == current, !Task.isCancelled, isAuthorized() else { return }
            var options: [UIApplication.OpenExternalURLOptionsKey: Any] = [:]
            #if os(tvOS)
            // tvOS also routes official title URLs through its system link handler.
            // Universal-links-only rejects Apple TV titles even with the TV app installed.
            if link.service != .appleTV && link.service != .netflix {
                options[.universalLinksOnly] = true
            }
            #endif
            if await openURL(link.url, options) { return }
        } catch {
            guard generation == current, !Task.isCancelled, !(error is CancellationError), isAuthorized() else { return }
        }
        guard generation == current, !Task.isCancelled, isAuthorized() else { return }
        PlozzLog.playback.error("Unable to open the imported external media link.")
        failed = true
    }
}

private struct ExternalMediaOpeningFailure: ViewModifier {
    let opener: ExternalMediaOpening
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .alert("Couldn't Open Link", isPresented: Binding(
                get: { visible && opener.failed },
                set: { if visible { opener.failed = $0 } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check the link file and that the destination app is available on this device.")
            }
            .onAppear { visible = true }
            .onDisappear {
                visible = false
                opener.cancel()
            }
    }
}

public extension View {
    func externalMediaOpeningFailures(_ opener: ExternalMediaOpening) -> some View {
        modifier(ExternalMediaOpeningFailure(opener: opener))
    }
}
#endif
