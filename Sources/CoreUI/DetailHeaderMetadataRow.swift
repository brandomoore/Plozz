import SwiftUI
import CoreModels

private struct DetailHeaderSettingsKey: EnvironmentKey {
    static let defaultValue: DetailPageSettingsModel? = nil
}

public extension EnvironmentValues {
    var detailHeaderSettings: DetailPageSettingsModel? {
        get { self[DetailHeaderSettingsKey.self] }
        set { self[DetailHeaderSettingsKey.self] = newValue }
    }
}

/// One line at every width; channel layouts yield first, then formats individually, before
/// lower-priority ratings.
/// Only an overflowing row opens a disclosure; fully visible metadata is static.
public struct DetailHeaderMetadataRow: View {
    private let ratings: [ExternalRating]
    private let badges: [MediaBadge]
    private let familyGuidanceAge: Double?
    @State private var showsDetails = false
    @Environment(\.metadataTextScale) private var textScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var chevronFontSize: CGFloat = 12

    public init(ratings: [ExternalRating], badges: [MediaBadge], familyGuidanceAge: Double? = nil) {
        self.ratings = ratings
        self.badges = badges
        self.familyGuidanceAge = familyGuidanceAge
    }

    public var body: some View {
        if !ratings.isEmpty || !badges.isEmpty || familyGuidanceAge != nil {
            ViewThatFits(in: .horizontal) {
                metadataLine(ratingCount: ratings.count, badgeCount: badges.count, showsDisclosure: false)
                    .accessibilityIdentifier("detail-header-metadata-inline")
                metadataLine(
                    ratingCount: ratings.count, badgeCount: badges.count, showsDisclosure: false, compact: true
                )
                .accessibilityIdentifier("detail-header-metadata-inline")

                Button { showsDetails = true } label: {
                    ViewThatFits(in: .horizontal) {
                        ForEach(previews, id: \.self) { preview in
                            metadataLine(
                                ratingCount: preview.ratingCount, badgeCount: preview.badgeCount,
                                compact: preview.compact
                            )
                        }
                        disclosureChevron
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityHint(Text(detailsTitle))
                .accessibilityIdentifier("detail-header-metadata")
            }
            .lineLimit(1)
            .buttonStyle(.plain)
            .plozzForeground(.primary)
            .frame(maxWidth: .infinity, alignment: .center)
            .plozzSheet(isPresented: $showsDetails) {
                NavigationStack {
                    List {
                        if !ratings.isEmpty || familyGuidanceAge != nil {
                            Section("Ratings") {
                                if let familyGuidanceAge {
                                    HStack {
                                        Text("Recommended age")
                                        Spacer()
                                        FamilyGuidanceAgeBadge(age: familyGuidanceAge)
                                    }
                                }
                                ForEach(ratings) { rating in
                                    HStack {
                                        Text(verbatim: rating.displayName)
                                        Spacer()
                                        RatingBadge(rating: rating)
                                    }
                                }
                            }
                        }
                        if !badges.isEmpty {
                            Section("Picture & sound") {
                                ForEach(badges) { badge in
                                    MediaBadgeChip(badge: badge)
                                }
                            }
                        }
                    }
                    .lineLimit(nil)
                    .navigationTitle(Text(detailsTitle))
                    #if os(iOS)
                    .toolbarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsDetails = false }
                        }
                    }
                }
                .environment(\.metadataTextScale, 1)
            }
        }
    }

    private struct Preview: Hashable {
        let ratingCount: Int
        let badgeCount: Int
        let compact: Bool
    }

    private var previews: [Preview] {
        // ViewThatFits needs a globally unique identity for every flattened candidate.
        (0...ratings.count).reversed().flatMap { ratingCount in
            (0...badges.count).reversed().flatMap { badgeCount in
                [false, true].map { compact in
                    Preview(ratingCount: ratingCount, badgeCount: badgeCount, compact: compact)
                }
            }
        }
    }

    static func formatChip(
        _ badge: MediaBadge, compact: Bool, adjacentSpacing: CGFloat?
    ) -> MetadataMediaBadgeChip {
        MetadataMediaBadgeChip(
            badge: badge, adjacentSpacing: adjacentSpacing, abbreviated: true, drawsChannelLayout: !compact
        )
    }

    /// - Parameter compact: the narrower form, which draws no channel layouts and has tighter
    ///   gaps between formats. VoiceOver still speaks the layouts.
    private func metadataLine(
        ratingCount: Int, badgeCount: Int, showsDisclosure: Bool = true, compact: Bool = false
    ) -> some View {
        let formatGap: CGFloat? = compact
            ? 8 * textScale * MetadataBadgeSpacing.textScale(for: dynamicTypeSize) : nil
        return WrappingHStackLayout(spacing: 12 * textScale, lineSpacing: 8 * textScale) {
            if let familyGuidanceAge {
                FamilyGuidanceAgeBadge(age: familyGuidanceAge)
            }
            ForEach(Array(ratings.prefix(ratingCount))) { RatingBadge(rating: $0) }
            ForEach(Array(badges.prefix(badgeCount))) {
                Self.formatChip($0, compact: compact, adjacentSpacing: formatGap)
            }
            if showsDisclosure {
                disclosureChevron.accessibilityHidden(
                    familyGuidanceAge != nil || ratingCount > 0 || badgeCount > 0
                )
            }
        }
        .fixedSize(horizontal: true, vertical: true)
    }

    private var disclosureChevron: some View {
        Image(systemName: "chevron.forward")
            .font(textScale == 1 ? .caption.weight(.semibold) : .system(size: chevronFontSize * textScale, weight: .semibold))
            .plozzForeground(.secondary)
            .accessibilityLabel(Text(detailsTitle))
    }

    private var detailsTitle: LocalizedStringResource {
        if ratings.isEmpty && familyGuidanceAge == nil { return "Picture & sound" }
        if badges.isEmpty { return "Ratings" }
        return "Ratings & formats"
    }
}
