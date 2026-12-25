#if os(macOS)
import CoreModels
import HomeBrowseKit
import SharedRendering
import SwiftUI

extension MacLibrary {
    func homePreview(for id: HomeRowID) -> MacHomeRowEditor.Preview? {
        if id == .liveTV { return liveCatalog.snapshot.channels.first.map { .live($0) } }
        if id == .libraries, let entry = homeLibraries.first {
            return .library(entry, showServer: !additional.isEmpty)
        }
        let row = homePresentations(saved: feeds.watchlist ?? []).first { $0.id == id }
        switch row?.source {
        case .home(let shelf) where !shelf.items.isEmpty:
            return .media(.init(items: Array(shelf.items.prefix(8)), nativeStyle: shelf.style == .landscape ? .landscape : .poster))
        case .library(let shelf) where !shelf.section.items.isEmpty:
            return .media(.init(items: Array(shelf.section.items.prefix(CollectionCoverLayout.sampleLimit)),
                                nativeStyle: shelf.cardStyle == .landscape ? .landscape : .poster))
        default: return nil
        }
    }
}

struct MacHomeLayoutPicker: View {
    @Binding var style: CollectionSection.CardStyle?

    var body: some View {
        Picker("Layout", selection: $style) {
            Text("Default").tag(CollectionSection.CardStyle?.none)
            ForEach(CollectionSection.CardStyle.allCases, id: \.self) { style in
                Text(style.title).tag(Optional(style))
            }
        }.labelsHidden().pickerStyle(.segmented)
    }
}

struct MacUpcomingCategories: View {
    @Binding var included: Set<UpcomingHomeCategory>

    var body: some View {
        VStack(alignment: .leading) {
            Text("Include").font(.headline)
            ForEach(UpcomingHomeCategory.allCases, id: \.self) { category in
                Toggle(isOn: Binding(get: { included.contains(category) }, set: { enabled in
                    if enabled { included.insert(category) } else { included.remove(category) }
                })) { Text(category.title) }
                .disabled(included == [category])
                .accessibilityIdentifier("upcoming-include-\(category.rawValue)")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MacUpcomingPreview: View {
    let library: MacLibrary
    let categories: Set<UpcomingHomeCategory>
    let appearance: HomeRowAppearance
    @Environment(\.macCardScale) private var scale

    var body: some View {
        let releases = library.homeReleases.releases(including: categories)
        if !releases.isEmpty {
            let spacing = 12 * scale
            let preferred = appearance.style?.macWidth ?? FeaturedArtwork.releaseDesktopWidth
            let layout = { (width: CGFloat) in
                MacRailLayout(width: width, preferredWidth: preferred, scale: scale, gap: 12, home: true)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(releases.prefix(8)) { release in
                        MacUpcomingCard(release: release, appearance: appearance)
                            .containerRelativeFrame(.horizontal) { width, _ in layout(width).cardWidth }
                            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                                layout(width).pitch - spacing
                            }
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .fixedSize(horizontal: false, vertical: true)
        } else if library.upcoming.isLoading {
            ProgressView("Loading…")
        } else if library.upcoming.failedSourceCount > 0 {
            MacUpcomingFailure(model: library.upcoming)
        } else {
            Text("No upcoming releases").foregroundStyle(.secondary)
        }
    }
}

struct MacHomeIssueView: View {
    let library: MacLibrary
    let issue: HomeSectionIssue
    var editor = false

    var body: some View {
        let home = library.home
        let dismissed = home.visibility.dismissedEmptyHomeRows.contains(issue.id)
        if editor || issue.reason != .empty || !dismissed {
            VStack(alignment: .leading, spacing: 6) {
                if !editor {
                    (home.visibility.homeRowName(for: issue.id).map { Text(verbatim: $0) } ?? issue.choice.macTitle)
                        .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                HStack {
                    Text(issue.summary).help(Text(issue.explanation))
                    Button("Retry") { library.revision = UUID() }
                        .disabled(library.shelves.loading || library.shelves.loadingServerRows || library.feeds.refreshing)
                    if issue.reason == .empty {
                        Button {
                            home.setEmptyHomeRowDismissed(!dismissed, id: issue.id)
                        } label: {
                            if dismissed { Text("Show empty message") } else { Text("Dismiss") }
                        }
                    }
                }
                if editor { Text(issue.explanation).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("home-issue-\(issue.id.presentationID)")
        }
    }
}
#endif
