#if DEBUG
package enum IPTVLineupProbe {
    package enum Event: String, CaseIterable, Sendable {
        case fullClientMaps, providerIDMaps, adapterMaps, projectionBuilds
        case nonemptySourceQueries, guideDownloads, guideImports
    }

    @TaskLocal package static var record: (@Sendable (Event) -> Void)?
}
#endif
