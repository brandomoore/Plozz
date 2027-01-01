import CoreGraphics
import Foundation
import SwiftUI
#if os(tvOS)
import UIKit
#endif

public struct LiveTVGlassLayout: Equatable, Sendable {
    public static let uhdScale: CGFloat = 1920.0 / 2560.0
    public static let uhdUIFactor: CGFloat = 1.2

    public var rowHeight: CGFloat
    public var rowGap: CGFloat
    public var cellGap: CGFloat
    public var cellRadius: CGFloat
    public var rulerHeight: CGFloat
    public var rulerRowGap: CGFloat
    public var rulerFontSize: CGFloat
    public var plateWidth: CGFloat
    public var plateLeadingInset: CGFloat
    public var plateLogoTrailingInset: CGFloat
    public var cellFontSize: CGFloat
    public var windowMinutes: Int

    public var leadingInset: CGFloat
    public var trailingInset: CGFloat
    public var heroBlockBottom: CGFloat
    public var heroBottomGap: CGFloat
    public var headingLeadingX: CGFloat

    public var uiScale: CGFloat
    public var panelWidth: CGFloat
    public var panelMargin: CGFloat

    public var pixelScale: CGFloat = 1
    public var guideSheetDrop: CGFloat = 0

    public var windowSeconds: TimeInterval { TimeInterval(windowMinutes * 60) }
    public var guideTop: CGFloat { heroBlockBottom + heroBottomGap + guideSheetDrop }
    public func ui(_ hd: CGFloat) -> CGFloat { hd * uiScale }

    public func withGuideSheet() -> LiveTVGlassLayout {
        var sheet = self
        sheet.guideSheetDrop = ui(12) + ui(10)
        sheet.rulerHeight = rulerHeight - ui(14)
        return sheet
    }

    public func withChannelList() -> LiveTVGlassLayout {
        var list = self
        list.heroBlockBottom = heroBlockBottom - ui(Self.channelListRise)
        return list
    }

    static let channelListRise: CGFloat = 196

    static func sideMargin(trailingInset: CGFloat, cellGap: CGFloat) -> CGFloat { trailingInset + cellGap }

    public static let hd1080 = LiveTVGlassLayout(
        rowHeight: 82, rowGap: 10, cellGap: 12, cellRadius: 24, rulerHeight: 52, rulerRowGap: 14, rulerFontSize: 22, plateWidth: 204,
        plateLeadingInset: 8, plateLogoTrailingInset: 30, cellFontSize: 28, windowMinutes: 120,
        leadingInset: sideMargin(trailingInset: 80, cellGap: 12), trailingInset: 80, heroBlockBottom: 330 - menuRowClearance, heroBottomGap: 28 + menuRowClearance,
        headingLeadingX: sideMargin(trailingInset: 80, cellGap: 12) - 4,
        uiScale: 1, panelWidth: 600, panelMargin: 40, pixelScale: 1)

    public static let menuRowClearance: CGFloat = 10

    public static let uhdBlockDrop: CGFloat = 32

    public static let uhd4K: LiveTVGlassLayout = {
        let u = uhdScale
        func z(_ n: CGFloat) -> CGFloat { (n * uhdUIFactor).rounded() }
        let row = 82 * u
        let referenceScale = row / 82
        let leading = sideMargin(trailingInset: 96 * u, cellGap: 10 * u)
        return LiveTVGlassLayout(
            rowHeight: row, rowGap: 10 * u, cellGap: 10 * u, cellRadius: 24 * u,
            rulerHeight: 72 * u, rulerRowGap: 14 * u, rulerFontSize: 19, plateWidth: (202 + 8) * u,
            plateLeadingInset: 8 * u / referenceScale,
            plateLogoTrailingInset: 22 * u / referenceScale, cellFontSize: 22, windowMinutes: 180,
            leadingInset: leading, trailingInset: 96 * u, heroBlockBottom: (z(330) - menuRowClearance) * u + uhdBlockDrop,
            heroBottomGap: (z(28) + menuRowClearance) * u,
            headingLeadingX: leading - 4 * u,
            uiScale: uhdUIFactor * u, panelWidth: 760 * u, panelMargin: 40 * u, pixelScale: u)
    }()

    public static func chooser(pixelWidth: CGFloat, pixelHeight: CGFloat) -> LiveTVGlassLayout {
        max(pixelWidth, pixelHeight) >= 3_840 && min(pixelWidth, pixelHeight) >= 2_160 ? .uhd4K : .hd1080
    }

    nonisolated(unsafe) public static var override: LiveTVGlassLayout?

    public static var active: LiveTVGlassLayout {
        if let override { return override }
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "PlozzLiveTVLayout")?.lowercased() {
        case "1080": return .hd1080
        case "4k": return .uhd4K
        default: break
        }
        #endif
        #if os(tvOS)
        let size = UIScreen.main.currentMode?.size ?? UIScreen.main.nativeBounds.size
        return chooser(pixelWidth: size.width, pixelHeight: size.height)
        #else
        return .hd1080
        #endif
    }
}

private struct LiveTVGlassLayoutKey: EnvironmentKey {
    static let defaultValue = LiveTVGlassLayout.hd1080
}

extension EnvironmentValues {
    public var liveTVGlassLayout: LiveTVGlassLayout {
        get { self[LiveTVGlassLayoutKey.self] }
        set { self[LiveTVGlassLayoutKey.self] = newValue }
    }
}

private struct LiveTVGlassLayoutTracking: ViewModifier {
    @State private var layout = LiveTVGlassLayout.active

    func body(content: Content) -> some View {
        content
            .environment(\.liveTVGlassLayout, layout)
            #if os(tvOS)
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.modeDidChangeNotification)) { _ in
                let next = LiveTVGlassLayout.active
                if next != layout { layout = next }
            }
            #endif
    }
}

extension View {
    public func liveTVGlassLayoutTracking() -> some View { modifier(LiveTVGlassLayoutTracking()) }
}
