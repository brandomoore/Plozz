#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

public typealias HeroFreshnessRefreshDriver = FeatureHomeCore.HeroFreshnessRefreshDriver

public extension View {
    @MainActor
    func trackHeroExposure(
        item: MediaItem?,
        isVisible: Bool,
        scopeID: ObjectIdentifier? = nil,
        onExposure: @escaping @MainActor (MediaItem) -> Void
    ) -> some View {
        observeHeroExposure(item: item, isVisible: isVisible, scopeID: scopeID, onExposure: onExposure)
    }
}
#endif
