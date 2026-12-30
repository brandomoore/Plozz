import CoreModels
import FeatureSettings
import MetadataKit

@MainActor
extension AppState {
    func makeMetadataSettingsDependencies() -> MetadataSettingsDependencies {
        let baseline = MetadataEnrichmentConfig.resolved()
        return MetadataSettingsDependencies(
            providers: metadataProviderSettingsModel,
            cacheBudget: cacheBudgetSettingsModel,
            tmdbKey: tmdbUserKeyModel,
            baselineOrder: baseline.order,
            baselineDisabled: baseline.disabledSources,
            diagnosticsSnapshot: { [mediaShare] in await mediaShare.metadataDiagnosticsSnapshot() },
            applyCacheBudgets: { [mediaShare] settings in await mediaShare.applyCacheBudgets(settings) },
            clearCaches: { [mediaShare] in await mediaShare.clearMetadataCaches() }
        )
    }
}
