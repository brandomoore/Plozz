#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct MediaArtworkChromeScrim: View, Equatable {
    private let hasTopChrome: Bool
    private let hasBottomChrome: Bool
    private let bottomStart: CGFloat
    private let bottomDepth: CGFloat
    private var edgeOutset: CGFloat = 0

    package func extendingEdges(by outset: CGFloat) -> Self {
        var result = self
        result.edgeOutset = max(0, outset)
        return result
    }

    public init(
        top: Bool,
        bottom: Bool,
        bottomStart: CGFloat = 0.52,
        bottomDepth: CGFloat = 0.78
    ) {
        self.hasTopChrome = top
        self.hasBottomChrome = bottom
        self.bottomStart = min(0.95, max(0.2, bottomStart))
        self.bottomDepth = min(1, max(0, bottomDepth))
    }

    public var body: some View {
        Group {
            if edgeOutset > 0 {
                GeometryReader { geometry in
                    let height = geometry.size.height + 2 * edgeOutset
                    LinearGradient(stops: stops.map {
                        .init(color: $0.color, location: ($0.location * geometry.size.height + edgeOutset) / height)
                    }, startPoint: .top, endPoint: .bottom)
                    .frame(width: geometry.size.width + 2 * edgeOutset, height: height)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            } else {
                LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
            }
        }
        .allowsHitTesting(false)
    }

    package var stops: [Gradient.Stop] {
        Self.gradientStops(top: hasTopChrome, bottom: hasBottomChrome, bottomStart: bottomStart, bottomDepth: bottomDepth)
    }

    package nonisolated static func gradientStops(
        top hasTopChrome: Bool,
        bottom hasBottomChrome: Bool,
        bottomStart: CGFloat = 0.52,
        bottomDepth: CGFloat = 0.78
    ) -> [Gradient.Stop] {
        let quiet = min(0.34, bottomStart)
        var stops: [Gradient.Stop] = []
        if hasTopChrome {
            stops += ArtworkGradientRamp.fadingStops(peak: 0.5, from: 0, to: quiet)
        } else {
            stops.append(.init(color: .clear, location: 0))
            stops.append(.init(color: .clear, location: quiet))
        }
        stops.append(.init(color: .clear, location: bottomStart))
        if hasBottomChrome {
            stops += ArtworkGradientRamp.stops(peak: bottomDepth, from: bottomStart, to: 1)
        } else {
            stops.append(.init(color: .clear, location: 1))
        }
        return stops
    }
}
#endif
