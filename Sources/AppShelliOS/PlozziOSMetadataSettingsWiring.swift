#if os(iOS)
import CoreModels
import FeatureSettings
import MetadataKit

@MainActor
extension PlozziOSAppModel {
    func makeMetadataSettingsDependencies() -> MetadataSettingsDependencies {
        let baseline = MetadataEnrichmentConfig.resolved()
        return MetadataSettingsDependencies(
            providers: metadataProviderSettingsModel,
            cacheBudget: cacheBudgetSettingsModel,
            tmdbKey: tmdbUserKeyModel,
            baselineOrder: baseline.order,
            baselineDisabled: baseline.disabledSources,
            diagnosticsSnapshot: { [mediaShareRuntime] in await mediaShareRuntime.metadataDiagnosticsSnapshot() },
            applyCacheBudgets: { [mediaShareRuntime] settings in await mediaShareRuntime.applyCacheBudgets(settings) },
            clearCaches: { [mediaShareRuntime] in await mediaShareRuntime.clearMetadataCaches() }
        )
    }
}
#endif
