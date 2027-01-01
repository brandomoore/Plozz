#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

enum PrototypePlayingGlass {
    static let panelTintOpacity = 0.4
    static let guideFrost: [(opacity: Double, location: Double)] = [(0.14, 0), (0.07, 0.4), (0.06, 1)]
    static let guideRimOpacity = 0.24

    struct GuideSheetStyle: Equatable {
        var systemGlass: Bool
        var frost: Bool
        var rimOpacity: Double
    }

    static func guideSheetStyle(overPicture: Bool) -> GuideSheetStyle {
        overPicture
            ? GuideSheetStyle(systemGlass: true, frost: false, rimOpacity: rimOpacity)
            : GuideSheetStyle(systemGlass: false, frost: true, rimOpacity: guideRimOpacity)
    }
    static let edgeSheenTopOpacity = 0.07
    static let edgeSheenBottomOpacity = 0.035
    static let edgeSheenWidth: CGFloat = 18
    static let rimOpacity = 0.12
    static let sheetPadding: CGFloat = 20
    static let sheetTopBelowHeroBlock: CGFloat = 40
    static let rulerInset: CGFloat = 10
    static let rulerShortening: CGFloat = 14
    static let bottomMargin: CGFloat = 28
    static let headingTopMargin: CGFloat = 14

    static let cellFillOpacity = 0.13
    static let quietCellFillOpacity = 0.07
    static let pureBlackCellGlassTintOpacity = 0.35
    static let pureBlackCellFillScale = 0.5
    static let pureBlackCellRimOpacity = 0.04
    static let cellRimOpacity = 0.08
    static let focusedPlateFillOpacity = 0.2
    static let focusedEndedInkOpacity = 0.45
    static let focusedTrackOpacity = 0.1
    static let restingTrackOpacity = 0.08
    static let rulerInkOpacity = 0.6
    static let quietInkOpacity = 0.36
    static let heroMetaOpacity = 0.6
    static let heroDescriptionOpacity = 0.82

    static let scrimTopOpacity = 0.4
    static let scrimBottomOpacity = 0.5
    static func scrimTopHeight(canvasHeight: CGFloat) -> CGFloat { min(canvasHeight * 0.25, 220) }
    static func scrimBottomHeight(canvasHeight: CGFloat) -> CGFloat { max(canvasHeight * 0.55, 420) }

    static func usesSDKGlass(
        hasPicture: Bool, isMultiview: Bool, reduceTransparency: Bool, increasedContrast: Bool, sdkHasLiquidGlass: Bool
    ) -> Bool {
        hasPicture && !isMultiview && !reduceTransparency && !increasedContrast && sdkHasLiquidGlass
    }

    static func showsIdleBackdrop(guideVisible: Bool, hasMountedPicture: Bool, retainingPicture: Bool) -> Bool {
        guideVisible && !hasMountedPicture && !retainingPicture
    }

    static func showsGuideFrost(isMultiview: Bool, reduceTransparency: Bool, increasedContrast: Bool) -> Bool {
        !isMultiview && !reduceTransparency && !increasedContrast
    }
}

struct PrototypeGuideSheetPlan: Equatable {
    let frame: CGRect
    let cornerRadius: CGFloat
    let rulerHeight: CGFloat
    let fitRows: Int
    let listHeight: CGFloat
    let rowsTop: CGFloat
    let padding: CGFloat
    let canvasWidth: CGFloat
    let rowPitch: CGFloat

    init(glass: LiveTVGlassLayout, canvas: CGSize, rowCount: Int, rowHeight: CGFloat? = nil, displayScale: CGFloat = 1) {
        let px = glass.pixelScale
        canvasWidth = canvas.width
        padding = PrototypePlayingGlass.sheetPadding * px
        rulerHeight = glass.rulerHeight - glass.ui(PrototypePlayingGlass.rulerShortening)
        let headingCenter = PrototypeGlassHeading.centerY(glass)
        let guideTop = headingCenter - rulerHeight / 2
        let top = min(
            guideTop - glass.ui(PrototypePlayingGlass.rulerInset),
            headingCenter - glass.ui(PrototypeGlassHeading.height) / 2 - glass.ui(PrototypePlayingGlass.headingTopMargin))
        rowsTop = guideTop + rulerHeight + glass.rulerRowGap
        let per = (rowHeight.map { LiveTVLayout.pixelAligned($0, scale: displayScale) } ?? glass.rowHeight) + glass.rowGap
        rowPitch = per
        let room = canvas.height - glass.ui(PrototypePlayingGlass.bottomMargin) - padding - rowsTop + glass.rowGap
        fitRows = max(1, min(rowCount, Int((room / per).rounded(.down))))
        let rowsBottom = rowsTop + CGFloat(fitRows) * per - glass.rowGap
        listHeight = min(LiveTVLayout.smallGap, glass.rowGap) + CGFloat(fitRows) * per - glass.rowGap
        cornerRadius = glass.cellRadius + padding
        let left = glass.leadingInset - padding
        let right = canvas.width - glass.trailingInset - glass.cellGap + padding
        frame = CGRect(x: left, y: top, width: right - left, height: rowsBottom + padding - top)
    }
}

private struct PrototypeGuideSheetPlanKey: EnvironmentKey {
    static let defaultValue: PrototypeGuideSheetPlan? = nil
}

extension EnvironmentValues {
    var prototypeGuideSheetPlan: PrototypeGuideSheetPlan? {
        get { self[PrototypeGuideSheetPlanKey.self] }
        set { self[PrototypeGuideSheetPlanKey.self] = newValue }
    }
}

struct PrototypeGuideListBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

struct IdleGuideBackdrop: View {
    let wallpaper: LiveTVGuideWallpaperModel

    var body: some View {
        ZStack {
            Color.black
            if let picture = wallpaper.picture {
                Image(decorative: picture, scale: 1).resizable().interpolation(.none)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func prototypePanelGlass<S: InsettableShape>(in shape: S) -> some View {
        background { PrototypePanelGlass(shape: shape) }
    }
}

struct PrototypePanelGlass<S: InsettableShape>: View {
    let shape: S
    var tintOpacity = PrototypePlayingGlass.panelTintOpacity
    var showsRim = true
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    var body: some View {
        Group {
            if reduceTransparency || reducePanelGlass {
                shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
            } else if #available(tvOS 26.0, *) {
                PlayerNativeGlassSurface(shape, glass: .regular.tint(.black.opacity(tintOpacity)))
            } else {
                shape.fill(.ultraThinMaterial).overlay { shape.fill(.black.opacity(tintOpacity)) }
            }
        }
        .overlay { shape.strokeBorder(.white.opacity(showsRim ? PrototypePlayingGlass.rimOpacity : 0), lineWidth: 1) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PrototypeGuideBacking: View {
    let frame: CGRect
    let cornerRadius: CGFloat
    let canvasWidth: CGFloat
    var isGlass = true
    let origin: CGPoint
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass

    init(glass: LiveTVGlassLayout, canvas: CGSize, origin: CGPoint, rowsBottom: CGFloat?, isGlass: Bool = true) {
        (frame, cornerRadius) = Self.placement(glass: glass, canvas: canvas, rowsBottom: rowsBottom)
        canvasWidth = canvas.width
        self.origin = origin
        self.isGlass = isGlass
    }

    static func placement(glass: LiveTVGlassLayout, canvas: CGSize, rowsBottom: CGFloat?) -> (frame: CGRect, cornerRadius: CGFloat) {
        let padding = PrototypePlayingGlass.sheetPadding * glass.pixelScale
        let radius = glass.cellRadius + padding
        let headingTop = PrototypeGlassHeading.centerY(glass) - glass.ui(PrototypeGlassHeading.height) / 2
        let top = min(glass.guideTop - glass.ui(PrototypePlayingGlass.rulerInset),
                      headingTop - glass.ui(PrototypePlayingGlass.headingTopMargin))
        let left = glass.leadingInset - padding
        let right = canvas.width - glass.trailingInset - glass.cellGap + padding
        let bottom = rowsBottom.map { min(canvas.height, $0 + padding) } ?? canvas.height + radius
        return (CGRect(x: left, y: top, width: right - left, height: max(0, bottom - top)), radius)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let style = PrototypePlayingGlass.guideSheetStyle(overPicture: isGlass)
        ZStack {
            if style.systemGlass {
                if reducePanelGlass {
                    shape.fill(Color(red: 20 / 255, green: 21 / 255, blue: 26 / 255))
                } else if #available(tvOS 26.0, *) {
                    PlayerNativeGlassSurface(shape)
                }
            }
            if style.frost {
                shape.fill(LinearGradient(
                    stops: PrototypePlayingGlass.guideFrost.map { .init(color: .white.opacity($0.opacity), location: $0.location) },
                    startPoint: .top, endPoint: .bottom))
            }
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        .white.opacity(style.rimOpacity + (reducePanelGlass ? 0 : PrototypePlayingGlass.edgeSheenTopOpacity)),
                        .white.opacity(style.rimOpacity + (reducePanelGlass ? 0 : PrototypePlayingGlass.edgeSheenBottomOpacity))
                    ],
                    startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
            .frame(width: frame.width, height: frame.height)
            .position(
                x: layoutDirection == .rightToLeft ? canvasWidth - (origin.x + frame.midX) : origin.x + frame.midX,
                y: origin.y + frame.midY)
    }
}

struct PrototypePlayingScrim: View {
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [.black.opacity(PrototypePlayingGlass.scrimTopOpacity), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: PrototypePlayingGlass.scrimTopHeight(canvasHeight: geometry.size.height))
                Spacer(minLength: 0)
                LinearGradient(
                    colors: [.clear, .black.opacity(PrototypePlayingGlass.scrimBottomOpacity)], startPoint: .top, endPoint: .bottom)
                    .frame(height: PrototypePlayingGlass.scrimBottomHeight(canvasHeight: geometry.size.height))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
