#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacFamilyGuidanceTile: View {
    let item: MediaItem
    let summary: FamilyGuidanceSummary
    @Environment(\.familyGuidanceProvider) private var provider
    @State private var presentation: Presentation?

    private struct Presentation: Identifiable {
        let id = UUID()
        let authorizationID: String?
    }

    var body: some View {
        Button {
            presentation = Presentation(authorizationID: provider?.contextID)
        } label: {
            HStack(spacing: 12) {
                FamilyGuidanceMark(size: 32, assets: .main)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "Common Sense").font(.headline)
                    if let overview = summary.overview {
                        Text(verbatim: overview.overviewPlainText).lineLimit(2).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if let quality = summary.qualityRating {
                    FamilyGuidanceStars(value: quality)
                }
                MacGuidanceAge(summary: summary)
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(CardGeometry.card)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: CardGeometry.radius))
        .accessibilityIdentifier("family-guidance-tile")
        .accessibilityHint("Open family guidance")
        .sheet(item: $presentation) { request in
            FamilyGuidanceReader(item: item, summary: summary, authorizationID: request.authorizationID) { summary, state, retry in
                MacFamilyGuidanceSheet(title: item.title, summary: summary, state: state, retry: retry)
            }
            .frame(width: 700, height: 440)
        }
    }
}

private struct MacGuidanceAge: View {
    let summary: FamilyGuidanceSummary
    @Environment(\.locale) private var locale

    var body: some View {
        if let age = summary.recommendedAge, age.isFinite, age > 0 {
            Text(verbatim: age.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + "+")
                .font(.title.bold()).monospacedDigit()
                .accessibilityLabel("Recommended age: \(age, format: .number.precision(.fractionLength(0...1)))+")
        }
    }
}

private struct MacFamilyGuidanceSheet: View {
    let title: String // l10n:content — media title
    let summary: FamilyGuidanceSummary
    let state: LoadState<FamilyGuidanceAvailability>
    let retry: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var selection: FamilyGuidancePage? = .overview

    var body: some View {
        let pages = FamilyGuidancePage.pages(summary: summary, guidance: state.guidance)
        let page = selection ?? .overview
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                FamilyGuidanceMark(size: 40, assets: .main)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(.title2.bold()).lineLimit(2).help(title)
                    Text(verbatim: "Common Sense Media").foregroundStyle(palette.secondaryText)
                }
                Spacer()
                if summary.recommendedAge != nil {
                    VStack {
                        MacGuidanceAge(summary: summary)
                        Text("Recommended age").font(.caption).foregroundStyle(palette.secondaryText)
                    }
                }
            }
            .padding(20)
            .accessibilityIdentifier("family-guidance-header")
            Divider()
            HStack(spacing: 0) {
                List(pages, id: \.self, selection: $selection) { entry in
                    Button { selection = entry } label: {
                        FamilyGuidanceMenuLabel(page: entry, guidance: state.guidance)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.borderless)
                    .tag(entry)
                    .accessibilityIdentifier(entry.identifier)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                // A full review can insert topics before the selected summary row.
                // Replace the menu as a unit rather than reentering AppKit's selection delegate.
                .id(pages)
                .frame(width: 260)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if page == .overview, let overview = summary.overview {
                            Text(verbatim: overview.overviewPlainText).font(.headline)
                        }
                        FamilyGuidanceDetailContent(page: page, summary: summary, state: state, retry: retry) {
                            Text(verbatim: $0).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    .padding(20)
                }
                .id(page)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .background { MacPageBackground(settings: true) }
        .tint(palette.accent)
        .accessibilityLabel("Family guidance")
        .onExitCommand { dismiss() }
        .onChange(of: pages) { _, updated in
            if !updated.contains(page) { selection = .overview }
        }
    }
}
#endif
