#if os(macOS)
import AetherEngine
import Combine
import CoreModels
import SharedRendering
import SwiftUI

extension MacPlayer {
    var drawerChapters: [MediaChapter] {
        chapterList(media: engine.mediaChapters, disc: engine.discChapters, duration: engine.duration)
    }

    var drawerChapterUpdates: AnyPublisher<[MediaChapter], Never> {
        engine.$mediaChapters.combineLatest(engine.$discChapters, engine.$duration.removeDuplicates())
            .map { [weak self] media, disc, duration in
                self?.chapterList(media: media, disc: disc, duration: duration) ?? []
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    private func chapterList(media: [ChapterInfo], disc: [ChapterInfo], duration: TimeInterval) -> [MediaChapter] {
        guard !isLive else { return [] }
        let video: PlaybackRequest? = if case .video(let video) = request { video } else { nil }
        return MacChapterTimeline.resolve(
            server: video?.usesUnidentifiedDiscTimeline == true ? [] : serverChapters,
            media: media.map { MediaChapter(start: $0.startSeconds, title: $0.name) },
            disc: disc.map { MediaChapter(start: $0.startSeconds, title: $0.name) },
            duration: duration.isFinite && duration > 0 ? duration : video?.item.runtime
        )
    }

    @discardableResult
    func seekToChapter(_ chapter: MediaChapter) -> Bool {
        guard drawerChapters.contains(chapter) else { return false }
        if let disc = engine.discChapters.first(where: { $0.startSeconds == chapter.start }),
           chapterList(media: engine.mediaChapters, disc: [], duration: engine.duration).isEmpty {
            // Only the engine knows the backend's offset from the disc title timeline.
            songs.stop()
            engine.selectChapter(id: disc.id)
            reveal()
            return true
        }
        return seek(chapter.start) != nil
    }
}

enum MacChapterTimeline {
    static func resolve(
        server: [MediaChapter], media: @autoclosure () -> [MediaChapter],
        disc: @autoclosure () -> [MediaChapter], duration: TimeInterval?
    ) -> [MediaChapter] {
        let provided = MediaChapter.normalized(server, duration: duration)
        if !provided.isEmpty { return provided }
        let embedded = MediaChapter.normalized(media(), duration: duration)
        return embedded.isEmpty ? MediaChapter.normalized(disc(), duration: duration) : embedded
    }

    static func visible(_ chapter: MediaChapter, hideSpoilers: Bool) -> MediaChapter {
        hideSpoilers ? MediaChapter(start: chapter.start) : chapter
    }
}

private extension MediaChapter {
    func label(number: Int) -> Text {
        if let title { Text(verbatim: title) }
        else { Text("Chapter \(number)", comment: "Fallback chapter title; the number is its position in the video's chapter list.") }
    }
}

struct MacPlayerChapterMenu: View {
    let player: MacPlayer
    let chapters: [MediaChapter]
    let hideSpoilers: Bool

    var body: some View {
        if !chapters.isEmpty {
            Menu("Chapters") {
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                    Button {
                        player.seekToChapter(chapter)
                    } label: {
                        MacChapterTimeline.visible(chapter, hideSpoilers: hideSpoilers).label(number: index + 1)
                    }
                }
            }
        }
    }
}

struct MacPlayerChapters: View {
    let player: MacPlayer
    let chapters: [MediaChapter]
    let hideSpoilers: Bool
    let dismiss: () -> Void
    @State private var currentID: MediaChapter.ID?
    @State private var leadingID: MediaChapter.ID?
    @State private var hasNext = false

    private static let spacing: CGFloat = 10
    private static let columns = 3

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: Self.spacing) {
                ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                    let visible = MacChapterTimeline.visible(chapter, hideSpoilers: hideSpoilers)
                    MacChapterCard(
                        chapter: visible, number: index + 1, current: currentID == chapter.id,
                        artwork: visible.imageURL == nil ? nil : player.panelContent?.chapterArt?(visible)
                    ) {
                        if player.seekToChapter(chapter) { dismiss() }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in
                        MediaRailLayout.slotWidth(available: width, count: Self.columns, spacing: Self.spacing)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $leadingID, anchor: .leading)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxX < geometry.contentSize.width - 1
        } action: { _, next in hasNext = next }
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, hasNext ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: Self.spacing * 3)
            }
        }
        .frame(height: 155, alignment: .top)
        .onChange(of: chapters, initial: true) { _, entries in
            let active = MediaChapter.currentID(in: entries, at: player.engine.currentTime, duration: player.engine.duration)
            currentID = active
            let index = entries.firstIndex { $0.id == active } ?? 0
            leadingID = entries.dropFirst(max(0, index - 1)).first?.id
        }
        .onReceive(player.engine.clock.$currentTime.combineLatest(player.engine.$duration)
            .map { MediaChapter.currentID(in: chapters, at: $0, duration: $1) }
            .removeDuplicates()) { id in
                if currentID != id { currentID = id }
            }
        .accessibilityIdentifier("player-chapters")
    }
}

private struct MacChapterCard: View {
    let chapter: MediaChapter
    let number: Int
    let current: Bool
    let artwork: AnyView?
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let title = chapter.label(number: number)
        let pattern: Duration.TimeFormatStyle.Pattern = chapter.start >= 3_600
            ? .hourMinuteSecond : .minuteSecond(padMinuteToLength: 2)
        let time = Text(Duration.seconds(chapter.start.rounded(.down)), format: .time(pattern: pattern))
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Rectangle()
                    .fill(.quaternary)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let artwork { artwork }
                        else { Image(systemName: "list.number").font(.title).foregroundStyle(.secondary) }
                    }
                    .clipShape(shape)
                    .overlay { if current { shape.strokeBorder(.primary, lineWidth: 2) } }
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    title.font(.headline).lineLimit(1)
                    HStack(spacing: 6) {
                        time.monospacedDigit()
                        if current { Image(systemName: "waveform").accessibilityHidden(true) }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(MacVideoButtonStyle(.artwork))
        .accessibilityLabel(title)
        .accessibilityValue(time)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("player-chapter-\(number)")
    }
}
#endif
