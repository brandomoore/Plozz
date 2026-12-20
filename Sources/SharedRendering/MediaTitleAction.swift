#if canImport(SwiftUI)
import CoreModels
import SwiftUI

/// A feature-owned destination shared by the native poster and title menus.
public struct MediaTitleAction {
    package let scope: String
    package let title: LocalizedStringResource
    package let symbol: String
    package let perform: @MainActor () -> Void

    public init(
        scope: String, title: LocalizedStringResource, symbol: String, perform: @escaping @MainActor () -> Void
    ) {
        self.scope = scope
        self.title = title
        self.symbol = symbol
        self.perform = perform
    }
}

@MainActor
public protocol MediaTitleActionProviding: AnyObject {
    func action(for item: MediaItem) -> MediaTitleAction?
}

public extension EnvironmentValues {
    @Entry var mediaTitleActions: (any MediaTitleActionProviding)? = nil
}
#endif
