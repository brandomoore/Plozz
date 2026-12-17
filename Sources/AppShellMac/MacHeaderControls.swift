#if os(macOS)
import CoreModels
import SwiftUI

extension RatingSource {
    var macSettingsLabel: SettingsSearchLabel {
        switch self {
        case .community: .localized("Community")
        case .critic: .localized("Critics")
        case .provider: .localized("Server ratings")
        default: .verbatim(displayName)
        }
    }
}

struct MacHeaderControls: View {
    @Binding var logo: HeroLogoSize
    @Binding var text: HeroTextSize
    @Binding var ratings: DetailPageSettings
    var homeRatings: Bool?
    @State var expanded = false
    private var prefix: String { homeRatings == nil ? "detail" : "hero" }

    var body: some View {
        sizeControl("Logo size", scale: logo.scale, position: Binding(
            get: { Double(logo.position) }, set: { logo = HeroLogoSize.allSizes[Int($0.rounded())] }
        ), count: HeroLogoSize.allSizes.count).macSetting("\(prefix)-logo-size")
        sizeControl("Text size", scale: text.scale, position: Binding(
            get: { Double(text.position) }, set: { text = HeroTextSize.allSizes[Int($0.rounded())] }
        ), count: HeroTextSize.allSizes.count).macSetting("\(prefix)-text-size")
        if homeRatings == nil {
            Toggle("Show ratings", isOn: $ratings.showsHeaderRatings).macSetting("detail-ratings")
        }
        if homeRatings ?? ratings.showsHeaderRatings {
            Picker("Maximum ratings shown", selection: $ratings.maxHeaderRatings) {
                ForEach(Array(DetailPageSettings.headerRatingCountRange), id: \.self) { count in
                    Text(count, format: .number).tag(count)
                }
            }
            .macSetting("\(prefix)-rating-count")
            DisclosureGroup("Rating sources & order", isExpanded: $expanded) {
                let order = ratings.orderedSources
                ForEach(order, id: \.self) { source in
                    let label = sourceLabel(source)
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { ratings.enabledRatingSources.contains(source) },
                            set: { enabled in
                                if enabled { ratings.enabledRatingSources.insert(source) }
                                else { ratings.enabledRatingSources.remove(source) }
                            }
                        )) { label.frame(maxWidth: .infinity, alignment: .leading) }
                        Button("Move Up", systemImage: "chevron.up") {
                            ratings.ratingSourceOrder = OrderedVisibilityList.moved(source, by: -1, in: order)
                        }
                        .disabled(source == order.first).help("Move Up").accessibilityHint(label)
                        Button("Move Down", systemImage: "chevron.down") {
                            ratings.ratingSourceOrder = OrderedVisibilityList.moved(source, by: 1, in: order)
                        }
                        .disabled(source == order.last).help("Move Down").accessibilityHint(label)
                    }
                    .labelStyle(.iconOnly)
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .macSetting("\(prefix)-rating-source-\(source.rawValue)")
                }
                Text("Server-defined scores keep their original order.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .macSetting("\(prefix)-rating-sources")
        }
        if homeRatings != false {
            Toggle("Show Common Sense age", isOn: $ratings.showsHeaderFamilyGuidance)
                .macSetting("\(prefix)-age")
        }
    }

    private func sourceLabel(_ source: RatingSource) -> Text {
        switch source.macSettingsLabel {
        case .localized(let title): Text(title)
        case .verbatim(let title): Text(verbatim: title)
        }
    }

    private func sizeControl(_ label: LocalizedStringResource, scale: Double, position: Binding<Double>,
                             count: Int) -> some View {
        LabeledContent {
            Slider(value: position, in: 0...Double(count - 1), step: 1) { Text(label) }
                .labelsHidden().frame(maxWidth: 220)
                .accessibilityValue(Text(scale, format: .percent))
            Text(scale, format: .percent).monospacedDigit().frame(width: 54, alignment: .trailing)
        } label: {
            Text(label)
        }
    }
}
#endif
