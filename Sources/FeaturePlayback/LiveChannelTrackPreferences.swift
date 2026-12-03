#if canImport(AVFoundation)
import CoreModels
import Foundation
import Observation

/// Shared by retained panes, not by channel IDs or provider-specific stream IDs.
@MainActor
@Observable
public final class LiveChannelTrackPreferences {
    private(set) var audioPreference: AudioLanguagePreference?
    public var audioLanguage: String? {
        get { preferredAudioLanguages(originalLanguage: nil).first }
        set { audioPreference = newValue.map(AudioLanguagePreference.language) }
    }
    public var subtitleMode: SubtitleMode
    public var subtitleLanguage: String?
    public var subtitleStyle: SubtitleStyle
    @ObservationIgnored private var styleObserver: NSObjectProtocol?
    @ObservationIgnored private let styleStore: SubtitleStyleStoring?

    public init(
        audioLanguage: String? = nil,
        subtitleMode: SubtitleMode = .off,
        subtitleLanguage: String? = nil,
        subtitleStyle: SubtitleStyle = .default,
        styleStore: SubtitleStyleStoring? = nil
    ) {
        self.audioPreference = audioLanguage.map(AudioLanguagePreference.language)
        self.subtitleMode = subtitleMode
        self.subtitleLanguage = subtitleLanguage
        self.subtitleStyle = subtitleStyle
        self.styleStore = styleStore
        if let styleStore {
            styleObserver = NotificationCenter.default.addObserver(
                forName: SubtitleStyleStore.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.subtitleStyle = styleStore.load().resolvedLiveTV
                }
            }
        }
    }

    /// Playback and Settings edit the same profile-scoped Live TV override.
    public func setSubtitleStyle(_ style: SubtitleStyle) {
        subtitleStyle = style
        guard let styleStore else { return }
        var preferences = styleStore.load()
        preferences.liveTV = style
        styleStore.save(preferences)
    }

    public var engineSubtitleStyle: SubtitleStyle { subtitleStyle }

    func preferredAudioLanguages(originalLanguage: String?) -> [String] {
        guard let audioPreference else { return [] }
        return AudioLanguagePolicy.preferredAudioLanguages(
            remembered: nil, preference: audioPreference,
            originalLanguage: originalLanguage, deviceLanguage: LanguageMatch.deviceLanguageCode
        )
    }

    public convenience init(namespace: String?, defaults: UserDefaults = .standard) {
        let playback = PlaybackSettingsStore(defaults: defaults, namespace: namespace).load()
        let subtitles = SubtitleBehaviorStore(defaults: defaults, namespace: namespace).load()
        let styleStore = SubtitleStyleStore(defaults: defaults, namespace: namespace)
        self.init(
            subtitleMode: subtitles.subtitleMode,
            subtitleLanguage: subtitles.preferredSubtitleLanguage ?? LanguageMatch.deviceLanguageCode,
            subtitleStyle: styleStore.load().resolvedLiveTV,
            styleStore: styleStore
        )
        audioPreference = playback.audioLanguagePreference
    }

    deinit {
        if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
    }
}
#endif
