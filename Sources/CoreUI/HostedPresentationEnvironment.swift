#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    /// Read `isEnabled` on the host. A hosted transform subscribes only on first render and can
    /// miss a focus gate opening before then.
    mutating func copyHostedPresentation(from source: EnvironmentValues, isEnabled: Bool) {
        colorScheme = source.colorScheme
        locale = source.locale
        layoutDirection = source.layoutDirection
        dynamicTypeSize = source.dynamicTypeSize
        displayScale = source.displayScale
        self.isEnabled = isEnabled
        redactionReasons = source.redactionReasons
        scenePhase = source.scenePhase
        themePalette = source.themePalette
        diagnosticSubmissionForm = source.diagnosticSubmissionForm
        episodeRailDiagnostics = source.episodeRailDiagnostics
        gradientBackgroundsEnabled = source.gradientBackgroundsEnabled
        homeAmbientBackdrop = source.homeAmbientBackdrop
        plozzShowsContentRatings = source.plozzShowsContentRatings
        artworkGradientTintSaturation = source.artworkGradientTintSaturation
        plozzMetrics = source.plozzMetrics
        plozzCardStyle = source.plozzCardStyle
        plozzCardFocusStyle = source.plozzCardFocusStyle
        copyCardCaptionPresentation(from: source)
        plozzContinueWatchingPresentation = source.plozzContinueWatchingPresentation
        plozzContinueWatchingPlaybackDetails = source.plozzContinueWatchingPlaybackDetails
        plozzArtworkSettings = source.plozzArtworkSettings
        plozzArtworkProviders = source.plozzArtworkProviders
        plozzArtworkArea = source.plozzArtworkArea
        plozzWatchStatusIndicator = source.plozzWatchStatusIndicator
        plozzWatchIndicatorColor = source.plozzWatchIndicatorColor
        plozzShowsUnwatchedEpisodeCount = source.plozzShowsUnwatchedEpisodeCount
        plozzShowsProgressBars = source.plozzShowsProgressBars
        plozzEpisodeCountBadgeStyle = source.plozzEpisodeCountBadgeStyle
        plozzSeerConnected = source.plozzSeerConnected
        plozzShowsLibraryStatusText = source.plozzShowsLibraryStatusText
        plozzReduceTransparency = source.plozzReduceTransparency
        plozzHardwareTier = source.plozzHardwareTier
        plozzNavigationStyle = source.plozzNavigationStyle
        plozzNavigationContentInset = source.plozzNavigationContentInset
        plozzNavigationRootContentInset = source.plozzNavigationRootContentInset
        plozzTopNavigationContentInsets = source.plozzTopNavigationContentInsets
        plozzTopNavigationScroll = source.plozzTopNavigationScroll
        mediaRowHeaderTrailingInset = source.mediaRowHeaderTrailingInset
        plozzPinnedSidebarActive = source.plozzPinnedSidebarActive
        plozzPinnedSidebarInteraction = source.plozzPinnedSidebarInteraction
        plozzRowTitleTightening = source.plozzRowTitleTightening
        plozzRowTitleOffset = source.plozzRowTitleOffset
        mediaItemActionHandler = source.mediaItemActionHandler
        mediaItemActionContext = source.mediaItemActionContext
        mediaItemNavigator = source.mediaItemNavigator
    }
}
#endif
