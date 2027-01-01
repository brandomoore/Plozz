#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVPlayerGuideOverlay: View {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    let playingChannelID: String
    let libraryCatalog: LiveTVLibraryCatalogRevision?
    let loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    let embedding: LiveChannelGuideEmbedding
    let tune: (String) -> Void
    let isPlayingArchive: Bool
    let replay: ((LiveTVProgram) -> Void)?

    @State private var selection = LiveTVGuideHeroSelection()
    @State private var railActive = false
    @State private var hasFocus = false
    @State private var guideOffset: TimeInterval = 0
    @State private var timeAnchor = LiveTVGuideClock.windowStart(for: Date())
    @State private var timelineOffset: CGFloat = 0
    @State private var restoring: Bool

    init(
        model: LiveTVModel, imports: LiveTVImportModel, playingChannelID: String,
        libraryCatalog: LiveTVLibraryCatalogRevision?,
        loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?,
        embedding: LiveChannelGuideEmbedding, tune: @escaping (String) -> Void,
        isPlayingArchive: Bool = false, replay: ((LiveTVProgram) -> Void)? = nil
    ) {
        self.model = model
        self.imports = imports
        self.playingChannelID = playingChannelID
        self.libraryCatalog = libraryCatalog
        self.loadLibraryGuide = loadLibraryGuide
        self.embedding = embedding
        self.tune = tune
        self.isPlayingArchive = isPlayingArchive
        self.replay = replay
        _restoring = State(initialValue: embedding.focusesPlayingChannel)
    }

    var body: some View {
        LiveTVBrowser(
            model: model, imports: imports,
            selection: selection,
            railActive: $railActive, hasFocus: $hasFocus,
            topRequest: 0, nowRequest: 0, guideOffset: $guideOffset,
            timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
            restoreFocusRequest: 1, isPresented: true, isRestoringFocus: restoring,
            restoresPlaybackFocus: true, watchOrigin: model.guideRow(for: playingChannelID),
            focusRestored: { _ in restoring = false },
            tune: { choose($0.channelID) },
            replay: replay.map { action in { program in embedding.didTune(); action(program) } },
            details: { choose($0.channelID) },
            openControls: {}, openSources: {}, openGuideTime: {},
            openToolbar: { embedding.back() },
            isLoading: false, loadFailed: false, reload: {},
            libraryCatalog: libraryCatalog, loadLibraryGuide: loadLibraryGuide,
            isEmbeddedInPlayer: true
        )
        .onAppear {
            selection.setRow(model.guideRow(for: playingChannelID))
            selection.setChannel(playingChannelID)
        }
        .accessibilityIdentifier("live-channel-guide-overlay")
    }

    private func choose(_ channelID: String) {
        embedding.didTune()
        if channelID != playingChannelID || isPlayingArchive { tune(channelID) }
    }
}
#endif
