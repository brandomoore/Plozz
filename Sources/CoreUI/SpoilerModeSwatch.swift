#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct SpoilerModeSwatch: View {
    private let mode: SpoilerSettings.Mode
    private let cornerRadius: CGFloat

    public init(mode: SpoilerSettings.Mode, cornerRadius: CGFloat = 12) {
        self.mode = mode
        self.cornerRadius = cornerRadius
    }

    private static let scenes: [[Color]] = [
        [Color(red: 0.18, green: 0.50, blue: 0.72), Color(red: 0.60, green: 0.26, blue: 0.54)],
        [Color(red: 0.86, green: 0.44, blue: 0.22), Color(red: 0.52, green: 0.18, blue: 0.42)],
        [Color(red: 0.20, green: 0.56, blue: 0.44), Color(red: 0.18, green: 0.30, blue: 0.60)]
    ]

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let spacing = w * 0.04
            let tileW = (w - spacing * 2) / 3
            HStack(alignment: .top, spacing: spacing) {
                ForEach(0..<3, id: \.self) { index in
                    episodeTile(index: index, width: tileW, height: h)
                }
            }
            .frame(width: w, height: h, alignment: .top)
        }
    }

    private func episodeTile(index: Int, width: CGFloat, height: CGFloat) -> some View {
        let tileCorner = min(cornerRadius, width * 0.16)
        return VStack(alignment: .leading, spacing: height * 0.08) {
            ZStack {
                switch mode {
                case .blur:
                    fakeStill(index: index).blur(radius: width * 0.10)
                case .placeholder:
                    placeholderArt(width: width)
                }
            }
            .frame(width: width, height: height * 0.60)
            .clipShape(RoundedRectangle(cornerRadius: tileCorner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: tileCorner, style: .continuous)
                    .strokeBorder(Color(white: 0.5).opacity(0.3), lineWidth: 1)
            )

            Capsule()
                .fill(Color.primary.opacity(0.16))
                .frame(width: width * 0.82, height: max(4, height * 0.07))
        }
        .frame(width: width)
    }

    private func fakeStill(index: Int) -> some View {
        let colors = Self.scenes[index % Self.scenes.count]
        return GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(
                    colors: [Color(red: 0.99, green: 0.82, blue: 0.40).opacity(0.85), .clear],
                    center: .init(x: 0.66, y: 0.34),
                    startRadius: 0,
                    endRadius: w * 0.7
                )
            }
        }
    }

    private func placeholderArt(width: CGFloat) -> some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.28, green: 0.22, blue: 0.52), Color(red: 0.68, green: 0.30, blue: 0.56)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(RadialGradient(
                    colors: [Color.white.opacity(0.9), Color.white.opacity(0.15)],
                    center: .center, startRadius: 0, endRadius: width * 0.2
                ))
                .frame(width: width * 0.34, height: width * 0.34)
                .offset(x: width * 0.14, y: -width * 0.08)
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(Color.black.opacity(0.22))
                    .frame(height: width * 0.24)
            }
        }
    }
}
#endif
