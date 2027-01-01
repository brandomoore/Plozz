#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

enum LiveTVSearchScope: Hashable {
    case all, channels, programs
}


struct LiveTVCategorySearchResults: View {
    let categories: [LiveTVBrowseCategory]
    let select: (String) -> Void
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .headline) private var tileHeight: CGFloat = 128

    var body: some View {
        VStack(alignment: .leading, spacing: LiveTVLayout.smallGap) {
            Text("Categories")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
            ScrollView(.horizontal) {
                LazyHStack(spacing: LiveTVLayout.gap) {
                    ForEach(categories) { category in
                        LiveTVCategoryTile(name: category.name, count: category.channelCount) {
                            select(category.name)
                        }
                        .frame(width: LiveTVCategoryTile.searchWidth)
                        .accessibilityIdentifier("live-tv-search-category-\(category.name)")
                    }
                }
                .padding(LiveTVLayout.gap)
            }
            .scrollIndicators(.hidden)
            .frame(height: tileHeight + LiveTVLayout.gap * 4)
            .padding(.horizontal, -LiveTVLayout.gap)
        }
        .accessibilityIdentifier("live-tv-search-categories")
    }
}

private struct LiveTVSearchResultsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var liveTVSearchResults: Bool {
        get { self[LiveTVSearchResultsKey.self] }
        set { self[LiveTVSearchResultsKey.self] = newValue }
    }
}

struct LiveTVSearchResults<Content: View>: View {
    let content: Content
    var body: some View { content.environment(\.liveTVSearchResults, true) }
}

struct LiveTVSearchFocusBoundary<Content: View>: View {
    @Environment(\.liveTVSearchResults) private var isSearchResult
    @ViewBuilder let content: () -> Content

    var body: some View {
        if isSearchResult {
            LiveTVSearchRowHost(content: content())
        } else {
            content()
        }
    }
}

import UIKit

struct LiveTVSearchRowHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    struct HostedContent: View {
        let content: Content
        let environment: EnvironmentValues
        var body: some View { content.environment(\.self, environment) }
    }

    func makeUIViewController(context: Context) -> UIHostingController<HostedContent> {
        let controller = UIHostingController(rootView: HostedContent(content: content, environment: context.environment))
        controller.view.backgroundColor = .clear
        controller.safeAreaRegions = []
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<HostedContent>, context: Context) {
        controller.rootView = HostedContent(content: content, environment: context.environment)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiViewController: UIHostingController<HostedContent>, context: Context
    ) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiViewController.sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingExpandedSize.height))
    }
}

#endif
