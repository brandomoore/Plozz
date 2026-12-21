#if canImport(SwiftUI)
import SwiftUI

/// Local scenery shared by Home previews and download presentation fixtures.
public struct HomePreviewArtwork: View {
    public init() {}

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let sky = Color(red: 0.55, green: 0.64, blue: 0.76)
            let hills = Color(red: 0.32, green: 0.40, blue: 0.52)
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [sky, hills], startPoint: .top, endPoint: .bottom)
                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: w * 0.09, height: w * 0.09)
                    .offset(x: w * 0.72, y: h * 0.16)
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h * 0.74))
                    path.addLine(to: CGPoint(x: w * 0.3, y: h * 0.4))
                    path.addLine(to: CGPoint(x: w * 0.52, y: h * 0.66))
                    path.addLine(to: CGPoint(x: w * 0.78, y: h * 0.34))
                    path.addLine(to: CGPoint(x: w, y: h * 0.58))
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()
                }
                .fill(hills.opacity(0.9))
                Path { path in
                    path.move(to: CGPoint(x: 0, y: h * 0.86))
                    path.addLine(to: CGPoint(x: w * 0.22, y: h * 0.66))
                    path.addLine(to: CGPoint(x: w * 0.46, y: h * 0.84))
                    path.addLine(to: CGPoint(x: w * 0.66, y: h * 0.62))
                    path.addLine(to: CGPoint(x: w, y: h * 0.8))
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.addLine(to: CGPoint(x: 0, y: h))
                    path.closeSubpath()
                }
                .fill(Color(red: 0.16, green: 0.20, blue: 0.27))
            }
        }
    }
}
#endif
