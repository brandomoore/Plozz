#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SharedRendering
import SwiftUI

extension MacLibrary {
    var hasMusicLibrary: Bool {
        ([self] + additional).contains { owner in
            owner.active && owner.provider is any MusicProvider && visibleLibraries(of: owner).contains(where: \.isMusic)
        }
    }

    var qualitySupport: StreamingQualitySupport? {
        let supports = ([self] + additional).compactMap {
            ($0.provider as? any StreamingQualityProviding)?.streamingQualitySupport
        }
        guard !supports.isEmpty else { return nil }
        return supports.allSatisfy { $0 == .silo } ? .silo : .standard
    }

    func streamingOptions(for item: MediaItem, quality: StreamingQuality? = nil) -> StreamingPlaybackOptions {
        guard provider is any StreamingQualityProviding, !item.isExtra, !item.isTrailer else {
            return StreamingPlaybackOptions(quality: quality ?? .original)
        }
        let connection: StreamingConnection = provider.connectionLocality == .local ? .local : .remote
        var options = playback.settings.streaming.options(for: connection)
        if let quality { options.quality = quality }
        // The Mac URL player cannot apply the initialization repair Emby needs for HEVC.
        if provider.kind == .emby { options.codec = .preferH264 }
        return options
    }
}

struct MacStreamingPreferences: View {
    @Binding var settings: StreamingQualitySettings
    let support: StreamingQualitySupport

    var body: some View {
        MacSettingsSection(title: PlaybackFormSection.streaming.title, systemImage: "network") {
            MacQualityPreference(connection: .local, quality: $settings.local, support: support)
            MacQualityPreference(connection: .remote, quality: $settings.remote, support: support)
            LabeledContent("Transcoding codec") {
                Menu {
                    MacMenuChoices(support.codecs, selection: $settings.codec) { Text($0.title) }
                } label: {
                    Text(settings.codec.title)
                }
                .fixedSize()
            }.macSetting("quality-codec")
            if !support.codecs.contains(settings.codec) {
                Text("Choose a supported codec.").foregroundStyle(.red)
            }
            Toggle("Force transcoding", isOn: $settings.forceTranscoding).macSetting("quality-force")
            if settings.forceTranscoding { Text("May change HDR and audio formats.").foregroundStyle(.secondary) }
            if let notice = support.notice { Text(notice).foregroundStyle(.secondary) }
        }
    }
}

private struct MacQualityPreference: View {
    let connection: StreamingConnection
    @Binding var quality: StreamingQuality
    let support: StreamingQualitySupport
    @State private var editing: StreamingQuality?

    var body: some View {
        LabeledContent {
            Menu {
                MacQualityChoices(support: support, selection: $quality, editing: $editing)
            } label: { Text(quality.title) }
            .fixedSize()
        } label: { Text(connection.title) }
        .macSetting("quality-\(connection.rawValue)")
        .sheet(item: $editing) { value in
            MacCustomQualityEditor(quality: value, support: support) { quality = $0 }
        }
        if let error = support.validationMessage(for: quality) { Text(error).foregroundStyle(.red) }
    }
}

struct MacAudioPreferences: View {
    @Bindable var playback: PlaybackSettingsModel
    let policy: AudioPolicyModel
    let hasLibrary: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        let separate = !policy.overrides.isEmpty
        if hasLibrary {
            Toggle("Set separately for movies, TV shows & anime", isOn: Binding(
                get: { !policy.overrides.isEmpty },
                set: { policy.overrides = $0 ? AudioPolicy.smartDefaultOverrides() : [:] }
            )).macSetting("audio-separate")
            if separate {
                ForEach([ContentCategory.movie, .tvShow, .anime], id: \.self) { category in
                    language(category.displayName, selection: Binding(
                        get: { policy.overrides[category] ?? playback.settings.audioLanguagePreference },
                        set: { policy.overrides[category] = $0 }
                    )).macSetting("audio-language-\(category.rawValue)")
                }
            }
        }
        language(hasLibrary && separate ? ContentCategory.other.separateSettingTitle : "Preferred audio language",
                 selection: $playback.settings.audioLanguagePreference).macSetting("audio-language")
        if hasLibrary {
            Toggle("Remember audio per series", isOn: $playback.settings.rememberAudioTrackPerSeries)
                .macSetting("remember-audio")
        }
    }

    private func language(_ title: LocalizedStringResource, selection: Binding<AudioLanguagePreference>) -> some View {
        Picker(selection: selection) {
            ForEach(AudioLanguagePreference.pickerOptions, id: \.self) { preference in
                switch preference {
                case .original: Text("Original language").tag(preference)
                case .device: Text("Device language").tag(preference)
                case .language(let code):
                    Text(verbatim: TrackLabeling.trackLanguageName(forCode: code, in: locale) ?? code).tag(preference)
                }
            }
        } label: { Text(title) }
    }
}

struct MacSubtitlePreferences: View {
    @Bindable var behavior: SubtitleBehaviorModel
    let policy: SubtitlePolicyModel
    @Environment(\.locale) private var locale

    var body: some View {
        let separate = !policy.overrides.isEmpty
        let base = SubtitlePolicy.inheriting(from: behavior.settings).basePolicy
        MacSettingsSection(title: "Behavior", systemImage: "captions.bubble") {
            Toggle("Set separately for movies, TV shows & anime", isOn: Binding(
                get: { !policy.overrides.isEmpty },
                set: { policy.overrides = $0 ? SubtitlePolicy.smartDefaultOverrides(base: base) : [:] }
            )).macSetting("subtitle-separate")
            if separate {
                ForEach([SubtitleContentCategory.movie, .tvShow, .anime], id: \.self) { category in
                    mode(category.displayName, selection: Binding(
                        get: { policy.overrides[category]?.mode ?? base.mode },
                        set: { policy.overrides[category, default: base].mode = $0 }
                    )).macSetting("subtitle-default-\(category.rawValue)")
                }
            }
            mode(separate ? SubtitleContentCategory.other.separateSettingTitle : "Show subtitles",
                 selection: $behavior.settings.subtitleMode).macSetting("subtitle-default")
            Picker("Subtitle language", selection: $behavior.settings.preferredSubtitleLanguage) {
                Text("Device Default").tag(String?.none)
                ForEach(SubtitleLanguageCatalog.languages, id: \.code) { language in
                    Text(verbatim: locale.localizedString(forLanguageCode: language.code) ?? language.name)
                        .tag(Optional(language.code))
                }
                if let saved = behavior.settings.preferredSubtitleLanguage,
                   !SubtitleLanguageCatalog.languages.contains(where: { $0.code == saved }) {
                    Text(verbatim: SubtitleLanguageCatalog.displayName(forCode: saved, in: locale) ?? saved).tag(Optional(saved))
                }
            }.macSetting("subtitle-language")
            Picker("SDH subtitles", selection: $behavior.settings.hearingImpairedPreference) {
                ForEach(HearingImpairedPreference.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.macSetting("subtitle-sdh")
        }
    }

    private func mode(_ title: LocalizedStringResource, selection: Binding<SubtitleMode>) -> some View {
        Picker(selection: selection) {
            ForEach(SubtitleMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
        } label: { Text(title) }
    }
}

struct MacLosslessAudioPreference: View {
    @AppStorage(LosslessAudioSettingsStore.storageKey) private var lossless = LosslessAudioSettingsStore.defaultEnabled

    var body: some View {
        Toggle("Prefer lossless audio", isOn: $lossless).macSetting("lossless-audio")
    }
}

struct MacVideoPreferences: View {
    @Bindable var playback: PlaybackSettingsModel
    @AppStorage(PlaybackReadAheadStore.storageKey) private var readAhead = PlaybackReadAhead.default
    @AppStorage(HDR10PlusConversion.storageKey) private var convertHDR10Plus = false

    var body: some View {
        MacSettingsSection(title: PlaybackFormSection.video.title, systemImage: "video") {
            Picker("Video upscaling", selection: $playback.settings.videoUpscaling) {
                ForEach(VideoUpscaling.allCases, id: \.self) { Text($0.title).tag($0) }
            }.macSetting("video-upscaling")
            Picker("Dolby Vision Profile 7", selection: $playback.settings.dolbyVisionProfile7) {
                ForEach(DolbyVisionProfile7Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.macSetting("dolby-vision-profile7")
            Toggle("Convert HDR10+ to Dolby Vision", isOn: $convertHDR10Plus)
                .macSetting("hdr10-plus-conversion")
            Picker("Video buffer", selection: $readAhead) {
                ForEach(PlaybackReadAhead.allCases, id: \.self) { Text($0.title).tag($0) }
            }.macSetting("read-ahead")
        }
    }
}

struct MacSkipPreferences: View {
    @Bindable var playback: PlaybackSettingsModel
    @State private var expanded: Set<ContentCategory>

    init(playback: PlaybackSettingsModel, searchTarget: String?) {
        self.playback = playback
        let entry = searchTarget.flatMap { SettingsSearchCatalog.entry(id: $0) }
        let category = entry?.page == .skipMarkers ? entry?.contentCategory : nil
        _expanded = State(initialValue: category.map { [$0] } ?? [])
    }

    var body: some View {
        MacSettingsSection(title: PlaybackFormSection.skipMarkers.title, systemImage: "forward.end") {
            Toggle("Skip intros, credits & more", isOn: Binding(
                get: { playback.settings.skipMarkersEnabled },
                set: { playback.settings.setSkipMarkersEnabled($0) }
            )).macSetting("skip-intros")
            if playback.settings.skipMarkersEnabled {
                Picker("Default behavior", selection: Binding(get: { playback.settings.skipIntros }, set: { mode in
                    playback.settings.skipIntros = mode
                    if mode == .autoDelay, playback.settings.skipAutomaticDelaySeconds == 0 {
                        playback.settings.setSkipAutomaticDelay(Int(SkipIntrosMode.autoSkipDelay))
                    }
                })) {
                    ForEach(SkipIntrosMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }.macSetting("skip-default")
                if playback.settings.skipIntros == .autoDelay {
                    delay(Binding(get: { playback.settings.configuredSkipDelay() },
                                  set: { playback.settings.setSkipAutomaticDelay($0) })).macSetting("skip-default-delay")
                }
                ForEach(ContentCategory.allCases, id: \.self) { category in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded.contains(category) },
                        set: { if $0 { expanded.insert(category) } else { expanded.remove(category) } }
                    )) {
                        Toggle("Enable skipping", isOn: Binding(
                            get: { playback.settings.skipContentCategories.contains(category) },
                            set: { enabled in
                                if enabled { playback.settings.skipContentCategories.insert(category) }
                                else { playback.settings.skipContentCategories.remove(category) }
                            }
                        )).macSetting("skip-content-\(category.rawValue)")
                        if playback.settings.skipContentCategories.contains(category) {
                            ForEach(MediaSegment.Kind.skippable, id: \.self) { kind in
                                rule(kind, category)
                            }
                        }
                    } label: { Text(category.separateSettingTitle) }
                }
            }
        }
    }

    @ViewBuilder private func rule(_ kind: MediaSegment.Kind, _ category: ContentCategory) -> some View {
        let mode = Binding<SkipIntrosMode?>(get: {
            playback.settings.usesDefaultSkipRule(for: kind, category: category) ? nil
                : playback.settings.configuredSkipMode(for: kind, category: category)
        }, set: { mode in
            if let mode {
                playback.settings.setConfiguredSkipMode(mode, for: kind, category: category)
                if mode == .autoDelay, playback.settings.configuredSkipDelay(for: kind, category: category) == 0 {
                    playback.settings.setSkipAutomaticDelay(Int(SkipIntrosMode.autoSkipDelay), for: kind, category: category)
                }
            } else {
                playback.settings.useDefaultSkipRule(for: kind, category: category)
            }
        })
        Picker(selection: mode) {
            Text("Use default").tag(SkipIntrosMode?.none)
            ForEach(SkipIntrosMode.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        } label: { Text(kind.settingsTitle) }
        .macSetting("skip-rule-\(kind.rawValue)-\(category.rawValue)")
        if mode.wrappedValue == .autoDelay {
            delay(Binding(get: { playback.settings.configuredSkipDelay(for: kind, category: category) },
                          set: { playback.settings.setSkipAutomaticDelay($0, for: kind, category: category) }))
                .macSetting("skip-rule-\(kind.rawValue)-\(category.rawValue)-delay")
        }
    }

    private func delay(_ selection: Binding<Int>) -> some View {
        Picker("Skip after", selection: selection) {
            ForEach(PlaybackSettings.skipAutomaticDelayOptions, id: \.self) {
                Text(Duration.seconds($0), format: .units(allowed: [.seconds])).tag($0)
            }
        }
    }
}
#endif
