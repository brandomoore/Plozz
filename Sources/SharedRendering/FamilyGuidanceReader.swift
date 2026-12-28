import CoreModels
import CoreNetworking
import SwiftUI

private struct FamilyGuidanceProviderKey: EnvironmentKey {
    static let defaultValue: (any FamilyGuidanceLoading)? = nil
}

public extension EnvironmentValues {
    var familyGuidanceProvider: (any FamilyGuidanceLoading)? {
        get { self[FamilyGuidanceProviderKey.self] }
        set { self[FamilyGuidanceProviderKey.self] = newValue }
    }
}

package struct FamilyGuidanceReader<Content: View>: View {
    private let item: MediaItem
    private let summary: FamilyGuidanceSummary
    private let authorizationID: String?
    private let content: (FamilyGuidanceSummary, LoadState<FamilyGuidanceAvailability>, @escaping () -> Void) -> Content
    @Environment(\.familyGuidanceProvider) private var provider
    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState<FamilyGuidanceAvailability> = .idle
    @State private var attempt = 0

    package init(
        item: MediaItem, summary: FamilyGuidanceSummary, authorizationID: String?,
        @ViewBuilder content: @escaping (FamilyGuidanceSummary, LoadState<FamilyGuidanceAvailability>, @escaping () -> Void) -> Content
    ) {
        self.item = item
        self.summary = summary
        self.authorizationID = authorizationID
        self.content = content
    }

    package var body: some View {
        Group {
            if provider?.contextID == authorizationID {
                content(displayedSummary, state) { attempt += 1 }
                    .task(id: attempt) { await load() }
            }
        }
        .onChange(of: provider?.contextID, initial: true) { _, current in
            if current != authorizationID { dismiss() }
        }
    }

    private var displayedSummary: FamilyGuidanceSummary {
        guard let guidance = state.guidance else { return summary }
        return FamilyGuidanceSummary(
            recommendedAge: guidance.summary.recommendedAge ?? summary.recommendedAge,
            qualityRating: guidance.summary.qualityRating ?? summary.qualityRating,
            overview: guidance.summary.overview ?? summary.overview
        )
    }

    private func load() async {
        guard let provider else {
            state = .loaded(.unavailable)
            return
        }
        guard !Task.isCancelled, provider.contextID == authorizationID else { return }
        state = .loading
        do {
            let result = try await provider.loadFamilyGuidance(for: item)
            try Task.checkCancellation()
            guard provider.contextID == authorizationID else { return }
            state = .loaded(result)
        } catch is CancellationError {
            if !Task.isCancelled { dismiss() }
        } catch {
            guard !Task.isCancelled, provider.contextID == authorizationID else { return }
            PlozzLog.app.error("Family guidance could not be loaded")
            state = .failed((error as? AppError) ?? .invalidResponse)
        }
    }
}

package enum FamilyGuidancePage: Hashable, Sendable {
    case overview, topic(String), reviews, discussion

    package static func pages(summary: FamilyGuidanceSummary, guidance: FamilyGuidance?) -> [Self] {
        var pages: [Self] = [.overview]
        pages += (guidance?.topics ?? []).map { .topic($0.id) }
        if summary.qualityRating != nil || !(guidance?.audienceRatings ?? []).isEmpty
            || guidance?.qualityOverview != nil {
            pages.append(.reviews)
        }
        if !(guidance?.talkingPoints ?? []).isEmpty { pages.append(.discussion) }
        return pages
    }

    package func topic(in guidance: FamilyGuidance?) -> FamilyGuidance.Topic? {
        guard case .topic(let id) = self else { return nil }
        return guidance?.topics.first { $0.id == id }
    }
}

package extension LoadState where Value == FamilyGuidanceAvailability {
    var guidance: FamilyGuidance? {
        guard case .loaded(.available(let guidance)) = self else { return nil }
        return guidance
    }
}

package extension FamilyGuidancePage {
    var identifier: String {
        switch self {
        case .overview: "family-guidance-overview"
        case .topic(let id): "family-guidance-topic-\(id)"
        case .reviews: "family-guidance-reviews"
        case .discussion: "family-guidance-discussion"
        }
    }
}

private struct FamilyGuidancePageLabel: View {
    let page: FamilyGuidancePage
    let guidance: FamilyGuidance?
    var isMenu = false

    var body: some View {
        switch page {
        case .overview:
            if isMenu { Text("Overview") } else { Text("What parents need to know") }
        case .topic:
            if let topic = page.topic(in: guidance) { Text(topic.label) }
        case .reviews: Text("Review scores")
        case .discussion: Text("Talk with your family")
        }
    }
}

package struct FamilyGuidanceMenuLabel: View {
    let page: FamilyGuidancePage
    let guidance: FamilyGuidance?

    package init(page: FamilyGuidancePage, guidance: FamilyGuidance?) {
        self.page = page
        self.guidance = guidance
    }

    package var body: some View {
        HStack(spacing: 14) {
            FamilyGuidancePageLabel(page: page, guidance: guidance, isMenu: true)
                .font(labelFont)
                #if os(tvOS)
                .lineLimit(2)
                #endif
                .frame(maxWidth: .infinity, alignment: .leading)
            if let topic = page.topic(in: guidance) {
                FamilyGuidanceIntensity(value: topic.rating)
            }
        }
    }

    private var labelFont: Font {
        #if os(tvOS)
        .system(size: 22, weight: .medium)
        #else
        .body.weight(.medium)
        #endif
    }
}

package struct FamilyGuidanceDetailContent<Reader: View>: View {
    let page: FamilyGuidancePage
    let summary: FamilyGuidanceSummary
    let state: LoadState<FamilyGuidanceAvailability>
    let retry: () -> Void
    let text: (String) -> Reader

    package init(
        page: FamilyGuidancePage, summary: FamilyGuidanceSummary, state: LoadState<FamilyGuidanceAvailability>,
        retry: @escaping () -> Void, @ViewBuilder text: @escaping (String) -> Reader
    ) {
        self.page = page
        self.summary = summary
        self.state = state
        self.retry = retry
        self.text = text
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            FamilyGuidancePageLabel(page: page, guidance: state.guidance)
                #if os(tvOS)
                .font(.system(size: 28, weight: .semibold))
                #else
                .font(.title2.bold())
                #endif
            if page == .reviews {
                FamilyGuidanceReviewScores(summary: summary, guidance: state.guidance)
                if let overview = state.guidance?.qualityOverview { text(overview) }
            } else if let guidance = state.guidance {
                switch page {
                case .overview:
                    if let overview = guidance.parentsNeedToKnow {
                        text(overview)
                    } else {
                        Text("Select a content topic to read its explanation.")
                    }
                case .topic:
                    if let topic = page.topic(in: guidance) {
                        FamilyGuidanceIntensity(value: topic.rating)
                        if let explanation = topic.explanation {
                            text(explanation)
                        } else {
                            Text("No explanation was provided for this topic.")
                        }
                    }
                case .discussion:
                    text(guidance.talkingPoints.joined(separator: "\n\n"))
                case .reviews: EmptyView()
                }
            } else {
                FamilyGuidanceStatus(state: state, retry: retry)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

package struct FamilyGuidanceStatus: View {
    let state: LoadState<FamilyGuidanceAvailability>
    let retry: () -> Void

    package init(state: LoadState<FamilyGuidanceAvailability>, retry: @escaping () -> Void) {
        self.state = state
        self.retry = retry
    }

    package var body: some View {
        switch state {
        case .idle, .loading:
            ProgressView("Loading family guidance…")
        case .failed(let error):
            Text(error.userMessage)
            Button("Retry", action: retry).accessibilityIdentifier("family-guidance-retry")
        case .loaded(.restricted):
            Text("Detailed guidance requires Plex Pass access for the account viewing this title.")
        case .empty, .loaded(.unavailable):
            Text("Detailed guidance is not available for this title.")
        case .loaded(.available):
            EmptyView()
        }
    }
}

private struct FamilyGuidanceIntensity: View {
    let value: Double?
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let value {
            HStack(spacing: 4) {
                ForEach(0..<5) { index in
                    Capsule().fill(palette.primaryText.opacity(Double(index) < value ? 0.85 : 0.15))
                        .frame(width: 13, height: 6)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Content level: \(value, format: .number.precision(.fractionLength(0...1))) out of 5")
        } else {
            Text("Not rated").font(.caption).foregroundStyle(palette.secondaryText)
        }
    }
}

private struct FamilyGuidanceReviewScores: View {
    let summary: FamilyGuidanceSummary
    let guidance: FamilyGuidance?
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Quality ratings, not age recommendations")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
            HStack {
                Text(verbatim: "Common Sense Media")
                Spacer()
                FamilyGuidanceStars(value: summary.qualityRating)
            }
            ForEach((guidance?.audienceRatings ?? []).filter { $0.audience != .official }) { rating in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if rating.audience == .parents { Text("Parents’ rating") } else { Text("Kids’ rating") }
                        Spacer()
                        FamilyGuidanceStars(value: rating.qualityRating)
                    }
                    if let age = rating.recommendedAge {
                        Text("Average recommended age: \(age, format: .number.precision(.fractionLength(0...1)))+")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
    }
}

package struct FamilyGuidanceStars: View {
    let value: Double?
    @Environment(\.themePalette) private var palette

    package init(value: Double?) { self.value = value }

    package var body: some View {
        if let value {
            HStack(spacing: 5) {
                ForEach(0..<5) { index in
                    Image(systemName: value >= Double(index) + 0.75 ? "star.fill" :
                            value >= Double(index) + 0.25 ? "star.leadinghalf.filled" : "star")
                }
            }
            .font(.subheadline)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Quality rating: \(value, format: .number.precision(.fractionLength(0...1))) out of 5")
        } else {
            Text("Not rated").font(.caption).foregroundStyle(palette.secondaryText)
        }
    }
}

package struct FamilyGuidanceMark: View {
    let size: CGFloat
    let assets: Bundle
    @Environment(\.themePalette) private var palette

    package init(size: CGFloat, assets: Bundle) {
        self.size = size
        self.assets = assets
    }

    package var body: some View {
        Image(palette.isLight ? "CommonSenseMediaOnLight" : "CommonSenseMedia", bundle: assets)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

package struct FamilyGuidanceAgeLabel: View {
    let age: Double
    let size: CGFloat
    let spacing: CGFloat
    let assets: Bundle
    @Environment(\.locale) private var locale

    package init(age: Double, size: CGFloat, spacing: CGFloat, assets: Bundle) {
        self.age = age
        self.size = size
        self.spacing = spacing
        self.assets = assets
    }

    package var body: some View {
        HStack(spacing: spacing) {
            FamilyGuidanceMark(size: size, assets: assets)
            Text(verbatim: age.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + "+")
                .monospacedDigit()
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Common Sense Media, recommended age \(age, format: .number.precision(.fractionLength(0...1))) and older")
        .accessibilityIdentifier("family-guidance-age-badge")
    }
}
