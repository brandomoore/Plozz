#if canImport(SwiftUI)
import CoreModels
import Observation
import SwiftUI

@MainActor
@Observable
public final class SubtitleStyleSettingsDestination {
    @ObservationIgnored private let makeContent: (Binding<SubtitleStyle>, Bool) -> AnyView

    public init(content: @escaping (Binding<SubtitleStyle>, Bool) -> AnyView) {
        makeContent = content
    }

    public func content(style: Binding<SubtitleStyle>, isLiveTV: Bool) -> AnyView {
        makeContent(style, isLiveTV)
    }
}
#endif
