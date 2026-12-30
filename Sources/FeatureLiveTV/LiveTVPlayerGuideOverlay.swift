import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVPlayerGuideOverlay: View {
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let playingChannelID: String
    let libraryCatalog: PrototypeLibraryCatalogRevision?
    let loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?
    let embedding: LiveChannelGuideEmbedding
    let tune: (String) -> Void
    let isPlayingArchive: Bool
    let replay: ((LiveTVPrototypeProgram) -> Void)?

    @State private var selectedID: String?
    @State private var rowID: LiveTVGuideRowID?
    @State private var railActive = false
    @State private var focusedProgram: LiveTVPrototypeProgram?
    @State private var hasFocus = false
    @State private var guideOffset: TimeInterval = 0
    @State private var timeAnchor = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 / 1_800) * 1_800)
    @State private var timelineOffset: CGFloat = 0
    @State private var restoring: Bool
    #if os(iOS)
    @Environment(\.playerUsesNativeGlass) private var nativeGlass
    @Environment(\.themePalette) private var palette
    #endif

    init(
        model: LiveTVPrototypeModel, imports: LiveTVPrototypeImportModel, playingChannelID: String,
        libraryCatalog: PrototypeLibraryCatalogRevision?,
        loadLibraryGuide: ((Set<String>, DateInterval) -> Void)?,
        embedding: LiveChannelGuideEmbedding, tune: @escaping (String) -> Void,
        isPlayingArchive: Bool = false, replay: ((LiveTVPrototypeProgram) -> Void)? = nil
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
        PrototypeBrowser(
            model: model, imports: imports,
            selectedID: $selectedID, selectedRowID: $rowID,
            railActive: $railActive, focusedProgram: $focusedProgram, hasFocus: $hasFocus,
            topRequest: 0, nowRequest: 0, guideOffset: $guideOffset,
            timeAnchor: $timeAnchor, timelineOffset: $timelineOffset,
            restoreFocusRequest: 1, isPresented: true, isRestoringFocus: restoring,
            restoresPlaybackFocus: true, watchOrigin: model.guideRow(for: playingChannelID),
            focusRestored: { _ in restoring = false },
            tune: { choose($0.channelID) },
            details: { choose($0.channelID) },
            replay: replay.map { action in
                { program in
                    embedding.didTune()
                    action(program)
                }
            },
            openControls: {}, openSources: {}, openGuideTime: {},
            openToolbar: { embedding.back() },
            isLoading: false, loadFailed: false, reload: {},
            libraryCatalog: libraryCatalog, loadLibraryGuide: loadLibraryGuide,
            isEmbeddedInPlayer: true
        )
        #if os(iOS)
        .environment(\.themePalette, nativeGlass ? .dark : palette)
        #endif
        .onAppear {
            rowID = model.guideRow(for: playingChannelID)
            selectedID = playingChannelID
        }
        .accessibilityIdentifier("live-channel-guide-overlay")
    }

    private func choose(_ channelID: String) {
        embedding.didTune()
        if isPlayingArchive || channelID != playingChannelID { tune(channelID) }
    }
}
