import CoreGraphics
import CoreModels
import Foundation
import Observation

@MainActor @Observable
public final class LiveTVGuideWallpaperModel {
    public typealias Render = @Sendable (LiveTVGuideWallpaper, LiveTVIdleGuidePicture.Tone) -> CGImage?

    static let lastShownKey = "com.plozz.liveTV.guideWallpaper.lastShown"

    public private(set) var picture: CGImage?

    @ObservationIgnored private(set) var shown: LiveTVGuideWallpaper?
    @ObservationIgnored private var choice: LiveTVGuideWallpaperChoice
    @ObservationIgnored private var tone = LiveTVIdleGuidePicture.Tone.black
    @ObservationIgnored private var turnIsDue = true
    @ObservationIgnored private var isOnScreen = false
    @ObservationIgnored private var made: [LiveTVGuideWallpaper: CGImage] = [:]
    @ObservationIgnored private var making: Task<Void, Never>?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let render: Render

    public init(
        choice: LiveTVGuideWallpaperChoice, defaults: UserDefaults = .standard,
        render: @escaping Render = { LiveTVIdleGuidePicture.image($0, $1) }
    ) {
        self.choice = choice
        self.defaults = defaults
        self.render = render
    }

    public func choose(_ choice: LiveTVGuideWallpaperChoice) {
        guard choice != self.choice else { return }
        self.choice = choice
        if isOnScreen { show(wanted) } else { prepare() }
    }

    public func guideChanged(isOpen: Bool, isVisible: Bool, tone: LiveTVIdleGuidePicture.Tone) {
        if tone != self.tone {
            self.tone = tone
            made = [:]
            picture = nil
        }
        if !isOpen { turnIsDue = true }
        isOnScreen = isOpen && isVisible
        if isOnScreen {
            let next = wanted
            if choice != .rotate || shown == nil || made[next] != nil { show(next) }
            turnIsDue = false
        }
        prepare()
    }

    private var wanted: LiveTVGuideWallpaper {
        switch choice {
        case .always(let wallpaper): wallpaper
        case .rotate: turnIsDue ? following : shown ?? following
        }
    }

    private var following: LiveTVGuideWallpaper {
        (shown ?? defaults.string(forKey: Self.lastShownKey).flatMap(LiveTVGuideWallpaper.init(rawValue:)))?.next ?? .horizon
    }

    private func show(_ wallpaper: LiveTVGuideWallpaper) {
        guard shown != wallpaper else { return }
        shown = wallpaper
        picture = made[wallpaper]
        if choice == .rotate { defaults.set(wallpaper.rawValue, forKey: Self.lastShownKey) }
        prepare()
    }

    private var needed: [LiveTVGuideWallpaper] {
        switch choice {
        case .always(let wallpaper): [wallpaper]
        case .rotate: [shown, following].compactMap { $0 }
        }
    }

    private func prepare() {
        let needed = needed
        made = made.filter { needed.contains($0.key) || $0.key == shown }
        guard making == nil, let missing = needed.first(where: { made[$0] == nil }) else { return }
        let priority: TaskPriority = missing == shown ? .userInitiated : .utility
        making = Task { [weak self, render, tone] in
            let image = await Task.detached(priority: priority) { render(missing, tone) }.value
            guard let self else { return }
            making = nil
            guard let image else { return }
            guard tone == self.tone else { return prepare() }
            made[missing] = image
            if missing == shown { picture = image }
            prepare()
        }
    }

    func finishPreparing() async {
        while let making { await making.value }
    }
}
