#if os(tvOS)
import AppIntents
import CoreNetworking
import FeatureLiveTV
import FeatureLiveTVCore

private func siriLog(_ message: String) {  // l10n:content — developer-facing log, never localized
    PlozzLog.boot("Siri \(message)")
}

struct LiveTVChannelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Channel" }
    static var defaultQuery: LiveTVChannelQuery { LiveTVChannelQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: .init(stringLiteral: name)) }

    init(_ item: LiveTVSiriSnapshot.Item) {
        id = item.id
        name = item.name
    }
}

struct LiveTVChannelQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LiveTVChannelEntity] {
        let wanted = Set(identifiers)
        let found = await LiveTVSiriSnapshotStore.loadForActiveProfile().channels.filter { wanted.contains($0.id) }.map(LiveTVChannelEntity.init)
        siriLog("channel ids asked=\(identifiers.count) found=\(found.count)")
        return found
    }

    func entities(matching string: String) async throws -> [LiveTVChannelEntity] {
        let found = LiveTVSiriSnapshot.matching(string, in: await LiveTVSiriSnapshotStore.loadForActiveProfile().channels)
            .prefix(25).map(LiveTVChannelEntity.init)
        siriLog("channel match chars=\(string.count) found=\(found.count)")
        return Array(found)
    }

    func suggestedEntities() async throws -> [LiveTVChannelEntity] {
        let channels = await LiveTVSiriSnapshotStore.loadForActiveProfile().channels
        siriLog("channel suggestions count=\(channels.count)")
        return channels.map(LiveTVChannelEntity.init)
    }
}

struct LiveTVSmartGuideEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Smart Guide" }
    static var defaultQuery: LiveTVSmartGuideQuery { LiveTVSmartGuideQuery() }

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: .init(stringLiteral: name)) }

    init(_ item: LiveTVSiriSnapshot.Item) {
        id = item.id
        name = item.name
    }
}

struct LiveTVSmartGuideQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LiveTVSmartGuideEntity] {
        let wanted = Set(identifiers)
        return await LiveTVSiriSnapshotStore.loadForActiveProfile().smartGuides.filter { wanted.contains($0.id) }.map(LiveTVSmartGuideEntity.init)
    }

    func entities(matching string: String) async throws -> [LiveTVSmartGuideEntity] {
        LiveTVSiriSnapshot.matching(string, in: await LiveTVSiriSnapshotStore.loadForActiveProfile().smartGuides).map(LiveTVSmartGuideEntity.init)
    }

    func suggestedEntities() async throws -> [LiveTVSmartGuideEntity] {
        await LiveTVSiriSnapshotStore.loadForActiveProfile().smartGuides.map(LiveTVSmartGuideEntity.init)
    }
}

struct SearchLiveTVIntent: ShowInAppSearchResultsIntent {
    static var title: LocalizedStringResource { "Search Live TV" }
    static var description: IntentDescription {
        IntentDescription("Searches the Live TV guide for channels and programs.")
    }
    static var searchScopes: [StringSearchScope] { [.tv, .general] }
    static let openAppWhenRun = true

    @Parameter(title: "Search", requestValueDialog: IntentDialog("What would you like to find?"))
    var criteria: StringSearchCriteria

    @Parameter(title: "When")
    var when: LiveTVSearchTimeAppEnum?

    @MainActor
    func perform() async throws -> some IntentResult {
        let said = LiveTVSiriSnapshot.searchTerm(criteria.term)
        let term = [said, when?.words].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        siriLog("search said=\(criteria.term.split(separator: " ").count) words=\(term.split(separator: " ").count) when=\(when?.rawValue ?? "none")")
        LiveTVLinkRouter.shared.deliver(.search(term))
        return .result()
    }
}

enum LiveTVSearchTimeAppEnum: String, AppEnum {
    case now, nextFewHours, tonight, anyTime

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Time" }
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] {
        [
            .now: DisplayRepresentation(title: "now", synonyms: ["on now", "right now"]),
            .nextFewHours: DisplayRepresentation(title: "in the next few hours", synonyms: ["soon", "later"]),
            .tonight: DisplayRepresentation(title: "tonight", synonyms: ["this evening"]),
            .anyTime: DisplayRepresentation(title: "any time", synonyms: ["this week", "coming up"]),
        ]
    }

    var words: String {
        switch self {
        case .now: "now"
        case .nextFewHours: "in the next few hours"
        case .tonight: "tonight"
        case .anyTime: "any time"
        }
    }
}

struct WatchLiveTVChannelIntent: AppIntent {
    static var title: LocalizedStringResource { "Watch Channel" }
    static var description: IntentDescription { IntentDescription("Tunes a Live TV channel.") }
    static let openAppWhenRun = true

    @Parameter(title: "Channel", requestValueDialog: IntentDialog("Which channel?"))
    var channel: LiveTVChannelEntity

    static var parameterSummary: some ParameterSummary { Summary("Watch \(\.$channel)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("watch channel")
        LiveTVLinkRouter.shared.deliver(.watch(channelID: channel.id))
        return .result()
    }
}

struct OpenLiveTVSmartGuideIntent: OpenIntent {
    static var title: LocalizedStringResource { "Open Smart Guide" }
    static var description: IntentDescription { IntentDescription("Shows a saved Smart Guide in Live TV.") }
    static let openAppWhenRun = true

    @Parameter(title: "Smart Guide", requestValueDialog: IntentDialog("Which Smart Guide?"))
    var target: LiveTVSmartGuideEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("smart guide")
        LiveTVLinkRouter.shared.deliver(.smartGuide(id: target.id))
        return .result()
    }
}

struct ShowMyLiveTVChannelsIntent: AppIntent {
    static var title: LocalizedStringResource { "Show My Channels" }
    static var description: IntentDescription { IntentDescription("Shows the Live TV guide with all your channels.") }
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        siriLog("my channels")
        LiveTVLinkRouter.shared.deliver(.myChannels)
        return .result()
    }
}

enum LiveTVSiriPhrases {
    @MainActor
    static func install(profileID: @escaping @MainActor () -> String?) {
        LiveTVSiriSnapshotStore.activeProfileID = profileID
        LiveTVSiriSnapshotStore.didSave = { PlozzVideoShortcuts.updateAppShortcutParameters() }
        PlozzVideoShortcuts.updateAppShortcutParameters()
    }
}
#endif
