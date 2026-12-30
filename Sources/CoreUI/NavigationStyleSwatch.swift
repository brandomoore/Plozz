#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private enum NavigationPreviewColors {
    static let bgTop = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let bgBottom = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let chrome = Color(red: 0.28, green: 0.28, blue: 0.32)
    static let chromeBorder = Color.white.opacity(0.16)
    static let itemIdle = Color.white.opacity(0.34)
    static let tileTop = Color(white: 0.30)
    static let tileBottom = Color(white: 0.22)
    static let tileBorder = Color.white.opacity(0.10)
}

private struct NavigationStyleMini: View {
    let style: NavigationStyle

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pad = min(w, h) * 0.10
            let availW = max(0, w - pad * 2)
            let availH = max(0, h - pad * 2)

            Group {
                switch style {
                case .tabBar: topBar(availW: availW, availH: availH)
                case .sidebar: sidebar(availW: availW, availH: availH)
                case .rail: rail(availW: availW, availH: availH)
                }
            }
            .frame(width: availW, height: availH, alignment: .topLeading)
            .padding(pad)
            .frame(width: w, height: h)
            .background(
                LinearGradient(
                    colors: [NavigationPreviewColors.bgTop, NavigationPreviewColors.bgBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    // MARK: Shared tab-item metrics

    private func tabThickness(_ availH: CGFloat) -> CGFloat { max(4, availH * 0.055) }
    private func tabLengthIdle(_ availH: CGFloat) -> CGFloat { availH * 0.15 }
    private func tabLengthActive(_ availH: CGFloat) -> CGFloat { availH * 0.22 }
    private func tabGap(_ availH: CGFloat) -> CGFloat { tabThickness(availH) * 1.2 }

    private func tabPill(availH: CGFloat, active: Bool) -> some View {
        let thick = tabThickness(availH)
        return Capsule(style: .continuous)
            .fill(active ? ThemePalette.brandBlue : NavigationPreviewColors.itemIdle)
            .frame(width: active ? tabLengthActive(availH) : tabLengthIdle(availH), height: thick)
    }

    // MARK: Top bar

    private func topBar(availW: CGFloat, availH: CGFloat) -> some View {
        let thick = tabThickness(availH)
        let chromePadV = thick * 0.75
        let chromePadH = thick * 1.3
        return VStack(spacing: availH * 0.09) {
            HStack(spacing: tabGap(availH)) {
                ForEach(0..<4, id: \.self) { i in
                    tabPill(availH: availH, active: i == 1)
                }
            }
            .padding(.vertical, chromePadV)
            .padding(.horizontal, chromePadH)
            .background(Capsule(style: .continuous).fill(NavigationPreviewColors.chrome))
            .overlay(Capsule(style: .continuous).strokeBorder(NavigationPreviewColors.chromeBorder, lineWidth: 1))
            .frame(maxWidth: .infinity, alignment: .center)

            posterRow(availH: availH)
        }
    }

    // MARK: Sidebar

    private func sidebar(availW: CGFloat, availH: CGFloat) -> some View {
        let thick = tabThickness(availH)
        return HStack(alignment: .top, spacing: availW * 0.06) {
            VStack(alignment: .leading, spacing: tabGap(availH)) {
                ForEach(0..<4, id: \.self) { i in
                    tabPill(availH: availH, active: i == 0)
                }
            }
            .padding(.vertical, thick)
            .padding(.horizontal, thick * 1.1)
            .background(
                RoundedRectangle(cornerRadius: thick * 1.6, style: .continuous)
                    .fill(NavigationPreviewColors.chrome)
            )
            .overlay(
                RoundedRectangle(cornerRadius: thick * 1.6, style: .continuous)
                    .strokeBorder(NavigationPreviewColors.chromeBorder, lineWidth: 1)
            )

            posterRow(availH: availH)
        }
    }

    // MARK: Library rail

    private func rail(availW: CGFloat, availH: CGFloat) -> some View {
        let dot = tabThickness(availH) * 2.2
        let railWidth = dot * 1.9
        return HStack(alignment: .top, spacing: availW * 0.06) {
            VStack(spacing: 0) {
                railDot(size: dot, active: false)
                    .padding(.bottom, dot * 0.7)
                railDot(size: dot, active: true)
                railDot(size: dot, active: false)
                    .padding(.top, tabGap(availH))
                railDot(size: dot, active: false)
                    .padding(.top, tabGap(availH))
                Spacer(minLength: 0)
                railDot(size: dot, active: false)
            }
            .padding(.vertical, dot * 0.5)
            .frame(width: railWidth, height: availH)
            .background(
                RoundedRectangle(cornerRadius: railWidth * 0.45, style: .continuous)
                    .fill(NavigationPreviewColors.chrome)
            )
            .overlay(
                RoundedRectangle(cornerRadius: railWidth * 0.45, style: .continuous)
                    .strokeBorder(NavigationPreviewColors.chromeBorder, lineWidth: 1)
            )

            posterRow(availH: availH)
        }
    }

    private func railDot(size: CGFloat, active: Bool) -> some View {
        Circle()
            .fill(active ? ThemePalette.brandBlue : NavigationPreviewColors.itemIdle)
            .frame(width: size, height: size)
    }

    // MARK: Shared page content

    private func barHeight(_ availH: CGFloat) -> CGFloat {
        let thick = tabThickness(availH)
        return thick + thick * 0.75 * 2
    }

    private func posterTileSize(availH: CGFloat) -> CGSize {
        let contentH = max(0, availH - barHeight(availH) - availH * 0.09)
        let h = contentH * 0.85
        return CGSize(width: h * (2.0 / 3.0), height: h)
    }

    private func posterRow(availH: CGFloat) -> some View {
        let size = posterTileSize(availH: availH)
        let gap = size.width * 0.22
        let corner = size.width * 0.12

        return HStack(spacing: gap) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [NavigationPreviewColors.tileTop, NavigationPreviewColors.tileBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .strokeBorder(NavigationPreviewColors.tileBorder, lineWidth: 1)
                    )
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

public struct NavigationStyleSwatch: View {
    private let style: NavigationStyle
    private let cornerRadius: CGFloat
    private static let screen = CGSize(width: 320, height: 180)

    public init(style: NavigationStyle, cornerRadius: CGFloat = 16) {
        self.style = style
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / Self.screen.width, geometry.size.height / Self.screen.height)
            NavigationStyleMini(style: style)
                .frame(width: Self.screen.width, height: Self.screen.height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: Self.screen.width * scale, height: Self.screen.height * scale, alignment: .topLeading)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color(white: 0.5).opacity(0.35), lineWidth: 1)
                )
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }
}
#endif
