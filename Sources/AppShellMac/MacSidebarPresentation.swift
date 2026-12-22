#if os(macOS)
import SwiftUI

@MainActor
@Observable
final class MacSidebarPresentation {
    static let inset: CGFloat = 8
    static let width: CGFloat = 248

    var columns: NavigationSplitViewVisibility = .automatic {
        didSet {
            if columns != .detailOnly { dismissPeek() }
        }
    }
    private(set) var isPeeking = false
    @ObservationIgnored private var atEdge = false

    func toggle() {
        columns = columns == .detailOnly ? .all : .detailOnly
    }

    func hover(_ phase: HoverPhase) {
        guard case .active(let point) = phase else {
            atEdge = false
            dismissPeek()
            return
        }
        let insideEdge = point.x <= Self.inset
        if columns == .detailOnly, insideEdge, !atEdge {
            isPeeking = true
        } else if point.x > Self.width + Self.inset {
            dismissPeek()
        }
        // Escape at the edge must not reopen the panel on the next vertical move.
        atEdge = insideEdge
    }

    func dismissPeek() {
        if isPeeking { isPeeking = false }
    }
}

struct MacSidebarPeek<Sidebar: View>: ViewModifier {
    let presentation: MacSidebarPresentation
    let sidebar: Sidebar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        let left: Edge = direction == .leftToRight ? .leading : .trailing
        content
            .overlay(alignment: left == .leading ? .leading : .trailing) {
                ZStack {
                    if presentation.isPeeking {
                        sidebar
                            .macCardPresentation(.framed)
                            .frame(width: MacSidebarPresentation.width)
                            .shadow(color: .black.opacity(0.22), radius: 12, y: 4)
                            .padding(MacSidebarPresentation.inset)
                            .transition(.move(edge: left).combined(with: .opacity))
                    }
                }
                .frame(width: MacSidebarPresentation.width + 2 * MacSidebarPresentation.inset)
                .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: presentation.isPeeking)
            }
            .onContinuousHover(perform: presentation.hover)
            .onDisappear { presentation.hover(.ended) }
    }
}
#endif
