#if canImport(UIKit)
import CoreUI
import FeatureLiveTVCore
import SwiftUI
import UIKit

/// Pure UIKit time ruler pinned above the guide grid.
/// Updates at 60/120 Hz directly from horizontal & vertical scroll offsets without triggering SwiftUI.
@MainActor
final class UIKitGuideTimeRulerView: UIView {
    private let sectionLabel = UILabel()
    #if os(tvOS)
    private let groupHeading = UIKitGuideSectionLabel()
    var showsGroupHeading = false {
        didSet {
            guard oldValue != showsGroupHeading else { return }
            updateSectionText()
            setNeedsLayout()
        }
    }
    #endif
    var canRevealCategories = false {
        didSet { if oldValue != canRevealCategories { updateSectionText() } }
    }
    private let timelineMaskContainer = UIView()
    private let ticksContainer = UIView()
    private let dayPillContainer = UIView()
    private let dayPillLabel = UILabel()
    private let nowMarkerView = UIImageView()
    private let horizontalFade = UIKitEdgeFadeMask()

    private var tickPool: [UILabel] = []
    private var visibleRange: Range<Int> = 0..<0

    private var start = Date()
    private var now = Date()
    private var span: TimeInterval = PrototypeLayout.timelineSpanSeconds
    private var timelineOffset: CGFloat = 0
    private var section: LiveTVGuideSection = .channels
    private var showsNowMarker = true
    private var metrics: UIKitGuideMetrics?
    private var environment: UIKitGuideEnvironment?

    private var timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private var midnightFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("E j:mm")
        return formatter
    }()

    private var weekdayWideFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter
    }()

    private var weekdayShortFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE")
        return formatter
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        sectionLabel.numberOfLines = 1
        sectionLabel.adjustsFontSizeToFitWidth = true
        sectionLabel.minimumScaleFactor = 0.8
        sectionLabel.accessibilityTraits = .header
        addSubview(sectionLabel)
        #if os(tvOS)
        groupHeading.isHidden = true
        addSubview(groupHeading)
        #endif

        timelineMaskContainer.backgroundColor = .clear
        timelineMaskContainer.clipsToBounds = true
        timelineMaskContainer.layer.mask = horizontalFade.layer
        addSubview(timelineMaskContainer)

        ticksContainer.backgroundColor = .clear
        timelineMaskContainer.addSubview(ticksContainer)

        dayPillContainer.isHidden = true
        dayPillContainer.clipsToBounds = true
        dayPillContainer.isUserInteractionEnabled = false
        dayPillLabel.numberOfLines = 1
        dayPillContainer.addSubview(dayPillLabel)
        addSubview(dayPillContainer)

        nowMarkerView.image = UIImage(systemName: "arrowtriangle.down.fill")
        nowMarkerView.contentMode = .scaleToFill
        nowMarkerView.isUserInteractionEnabled = false
        nowMarkerView.isAccessibilityElement = false
        nowMarkerView.layer.shadowColor = UIColor.black.cgColor
        nowMarkerView.layer.shadowRadius = 1
        nowMarkerView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(nowMarkerView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(
        start: Date,
        now: Date,
        span: TimeInterval,
        section: LiveTVGuideSection,
        showsNowMarker: Bool,
        metrics: UIKitGuideMetrics,
        environment: UIKitGuideEnvironment
    ) {
        let formattersChanged = self.environment?.locale != environment.locale
            || self.environment?.calendar != environment.calendar
            || self.environment?.timeZone != environment.timeZone
        let contentChanged = self.start != start || self.span != span || formattersChanged
            || self.metrics?.canvasWidth != metrics.canvasWidth
            || self.environment?.palette != environment.palette
            || self.environment?.scaledSectionFontSize != environment.scaledSectionFontSize
            || self.environment?.scaledRulerHeight != environment.scaledRulerHeight
            || self.environment?.direction != environment.direction

        self.start = start
        self.now = now
        self.span = span
        self.section = section
        self.showsNowMarker = showsNowMarker
        self.metrics = metrics
        self.environment = environment

        if formattersChanged {
            for formatter in [timeFormatter, midnightFormatter, weekdayWideFormatter, weekdayShortFormatter] {
                formatter.locale = environment.locale
                formatter.calendar = environment.calendar
                formatter.timeZone = environment.timeZone
            }
        }

        applyThemeAndSection()
        if contentChanged {
            visibleRange = 0..<0
            setNeedsLayout()
        } else {
            updateNowMarkerAndDayPill()
        }
    }

    func updateSection(_ section: LiveTVGuideSection) {
        guard self.section != section else { return }
        self.section = section
        updateSectionText()
    }

    private func updateSectionText() {
        guard let environment else { return }
        let sectionTitle = UIKitGuideLocalization.resolve(section.title, locale: environment.locale)
        var showsCategoryHint = canRevealCategories && section == .channels
        #if os(tvOS)
        groupHeading.isHidden = !showsGroupHeading
        if showsGroupHeading {
            groupHeading.configure(section, environment: environment)
            showsCategoryHint = canRevealCategories
        }
        sectionLabel.isHidden = showsGroupHeading && !showsCategoryHint
        #endif
        if showsCategoryHint {
            let title = UIKitGuideLocalization.resolve("Categories", locale: environment.locale)
            sectionLabel.text = environment.isRTL ? "\(title) ›" : "‹ \(title)"
            sectionLabel.textColor = UIColor(environment.palette.primaryText)
            sectionLabel.accessibilityLabel = title
        } else {
            sectionLabel.text = sectionTitle
            sectionLabel.textColor = UIColor(environment.palette.secondaryText)
            sectionLabel.accessibilityLabel = sectionTitle
        }
    }

    func setTimelineOffset(_ offset: CGFloat) {
        guard abs(timelineOffset - offset) >= 0.25 else { return }
        timelineOffset = offset
        layoutTicksAndFade()
        updateNowMarkerAndDayPill()
    }

    private func applyThemeAndSection() {
        guard let environment else { return }
        let palette = environment.palette
        updateSectionText()
        sectionLabel.font = .systemFont(ofSize: environment.scaledSectionFontSize, weight: .medium)
        sectionLabel.textAlignment = environment.isRTL ? .right : .left

        dayPillContainer.backgroundColor = UIColor(palette.cardOpaqueSurface)
        let captionSize = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        dayPillLabel.font = .systemFont(ofSize: captionSize, weight: .semibold)
        dayPillLabel.textColor = UIColor(palette.primaryText)

        nowMarkerView.tintColor = UIColor(palette.primaryText)
        nowMarkerView.layer.shadowOpacity = environment.contrast == .increased ? 0.95 : 0.65

        let tickFont = UIFont.monospacedDigitSystemFont(ofSize: captionSize, weight: .regular)
        let tickColor = UIColor(palette.primaryText)
        for label in tickPool {
            label.font = tickFont
            label.textColor = tickColor
            label.textAlignment = environment.isRTL ? .right : .left
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let metrics, let environment, bounds.width > 0 else { return }
        #if os(tvOS)
        let top = showsGroupHeading ? metrics.sectionHeaderHeight : 0
        groupHeading.place(in: CGRect(x: 0, y: 0, width: bounds.width, height: top))
        #else
        let top: CGFloat = 0
        #endif
        let height = bounds.height - top
        let isRTL = environment.isRTL
        let stationW = metrics.stationWidth
        let gap = PrototypeLayout.columnGap
        let timelineW = max(1, bounds.width - stationW - gap)

        let stationX = isRTL ? bounds.width - stationW : 0
        let timelineX = isRTL ? 0 : stationW + gap

        sectionLabel.frame = CGRect(
            x: stationX + PrototypeLayout.smallGap,
            y: top,
            width: max(0, stationW - PrototypeLayout.smallGap * 2),
            height: height
        )

        timelineMaskContainer.frame = CGRect(x: timelineX, y: top, width: timelineW, height: height)
        ticksContainer.frame = timelineMaskContainer.bounds

        layoutTicksAndFade()
        updateNowMarkerAndDayPill()
    }

    private func layoutTicksAndFade() {
        guard let metrics, let environment, timelineMaskContainer.bounds.width > 0 else { return }
        let timelineW = timelineMaskContainer.bounds.width
        let height = timelineMaskContainer.bounds.height
        let tickWidth = timelineW * 1_800 / metrics.viewportSeconds
        let count = Int(span / 1_800)
        guard tickWidth > 0, count > 0 else {
            for label in tickPool { label.isHidden = true }
            return
        }

        let perScreen = Int(ceil(metrics.viewportSeconds / 1_800))
        let first = Int(max(0, timelineOffset) / tickWidth)
        let lower = min(count, max(0, first - perScreen))
        let upper = min(count, first + perScreen * 2 + 1)
        let neededRange = lower..<upper

        let captionSize = UIFont.preferredFont(forTextStyle: .caption1).pointSize
        let tickFont = UIFont.monospacedDigitSystemFont(ofSize: captionSize, weight: .regular)
        let tickColor = UIColor(environment.palette.primaryText)
        let isRTL = environment.isRTL

        while tickPool.count < neededRange.count {
            let label = UILabel()
            label.font = tickFont
            label.textColor = tickColor
            label.numberOfLines = 1
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.8
            label.textAlignment = isRTL ? .right : .left
            ticksContainer.addSubview(label)
            tickPool.append(label)
        }

        let textChanged = visibleRange != neededRange
        visibleRange = neededRange

        #if os(iOS)
        let leadingInset = PrototypeLayout.rowInset
        #else
        let leadingInset: CGFloat = 0
        #endif

        for (slotIndex, tick) in neededRange.enumerated() {
            let label = tickPool[slotIndex]
            label.isHidden = false
            if textChanged || label.tag != tick {
                label.tag = tick
                let time = start.addingTimeInterval(TimeInterval(tick * 1_800))
                let isMidnight = environment.calendar.startOfDay(for: time) == time
                label.text = (isMidnight ? midnightFormatter : timeFormatter).string(from: time)
            }
            let rawX = CGFloat(tick) * tickWidth - timelineOffset
            let x = isRTL ? timelineW - rawX - tickWidth : rawX
            label.frame = CGRect(
                x: x + (isRTL ? 0 : leadingInset),
                y: 0,
                width: max(0, tickWidth - leadingInset),
                height: height
            )
        }

        if tickPool.count > neededRange.count {
            for idx in neededRange.count..<tickPool.count {
                tickPool[idx].isHidden = true
            }
        }

        let maxOffset = metrics.maximumTimelineOffset(span: span)
        let fade = PrototypeScrollFade(
            before: timelineOffset,
            after: maxOffset - timelineOffset,
            distance: PrototypeLayout.horizontalFade
        )
        horizontalFade.update(
            bounds: timelineMaskContainer.bounds,
            fadeSize: PrototypeLayout.horizontalFade,
            leadingStrength: fade.leading,
            trailingStrength: fade.trailing,
            horizontal: true,
            isRTL: isRTL
        )
    }

    private func updateNowMarkerAndDayPill() {
        guard let metrics, let environment, timelineMaskContainer.bounds.width > 0 else { return }
        let timelineFrame = timelineMaskContainer.frame
        let isRTL = environment.isRTL

        // Pinned weekday pill once browsing leaves today
        let pxPerSecond = metrics.timelineX(for: 1)
        let seconds = pxPerSecond > 0 ? timelineOffset / pxPerSecond : 0
        let leadingDate = start.addingTimeInterval(seconds.isFinite ? TimeInterval(seconds) : 0)
        if !environment.calendar.isDate(leadingDate, inSameDayAs: now) {
            let formatter = metrics.isCompact ? weekdayShortFormatter : weekdayWideFormatter
            let text = formatter.string(from: leadingDate)
            if dayPillLabel.text != text {
                dayPillLabel.text = text
            }
            dayPillLabel.sizeToFit()
            let pillWidth = dayPillLabel.bounds.width + PrototypeLayout.rowInset * 2
            let pillHeight = timelineFrame.height
            let pillX = isRTL ? timelineFrame.maxX - pillWidth : timelineFrame.minX
            dayPillContainer.frame = CGRect(x: pillX, y: timelineFrame.minY, width: pillWidth, height: pillHeight)
            dayPillContainer.layer.cornerRadius = pillHeight / 2
            dayPillLabel.frame = CGRect(
                x: PrototypeLayout.rowInset,
                y: 0,
                width: dayPillLabel.bounds.width,
                height: pillHeight
            )
            dayPillContainer.isHidden = false
        } else {
            dayPillContainer.isHidden = true
        }

        // Now triangle marker
        guard showsNowMarker else {
            nowMarkerView.isHidden = true
            return
        }
        let rawX = metrics.timelineWidth * now.timeIntervalSince(start) / metrics.viewportSeconds - timelineOffset
        if rawX >= 0, rawX <= timelineFrame.width {
            let markerSize = PrototypeNowMarker.size
            let centerX = isRTL ? timelineFrame.maxX - rawX : timelineFrame.minX + rawX
            nowMarkerView.frame = CGRect(
                x: centerX - markerSize.width / 2,
                y: timelineFrame.maxY - markerSize.height + PrototypeNowMarker.rulerOffset,
                width: markerSize.width,
                height: markerSize.height
            )
            nowMarkerView.isHidden = false
        } else {
            nowMarkerView.isHidden = true
        }
    }
}
#endif
