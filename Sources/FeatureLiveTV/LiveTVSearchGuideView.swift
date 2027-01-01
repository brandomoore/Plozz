#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct PrototypeSearchGuideMark: View {
    static let extraFillOpacity: CGFloat = 0.1
    static let recededFillOpacity: CGFloat = 0.035
    static let recededInkOpacity: CGFloat = 0.28
    static let recededLogoOpacity: CGFloat = 0.3
    @Environment(\.isFocused) private var focused

    var body: some View {
        RoundedRectangle(cornerRadius: LiveTVLayout.programRadius, style: .continuous)
            .fill(Color.white.opacity(Self.extraFillOpacity))
            .opacity(focused ? 0 : 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct PrototypeSearchMenu<Value: Hashable>: View {
    let items: [(value: Value, title: LocalizedStringResource)]
    @Binding var selection: Value
    var accessibilityIdentifier: String

    static var height: CGFloat { 56 }
    private static var fontSize: CGFloat { 22 }

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                ForEach(items, id: \.value) { item in Text(item.title).tag(item.value) }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 12) {
                Text(items.first { $0.value == selection }?.title ?? "")
                    .font(PlozzTypography.font(size: Self.fontSize, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(PlozzTypography.font(size: 20, weight: .bold))
                    .opacity(0.55)
            }
            .padding(.horizontal, 22)
            .frame(height: Self.height)
        }
        .menuStyle(.button)
        .buttonStyle(CapsuleStyle())
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private struct CapsuleStyle: ButtonStyle {
        @Environment(\.isFocused) private var isFocused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .foregroundStyle(isFocused ? Color(red: 0.043, green: 0.043, blue: 0.051) : Color.white)
                .background {
                    if isFocused {
                        Capsule().fill(Color(red: 0.961, green: 0.961, blue: 0.969))
                    } else {
                        Color.clear.liveTVGlassSurface(cornerRadius: PrototypeSearchMenu.height / 2, tinted: false)
                    }
                }
                .scaleEffect(isFocused && !reduceMotion ? 1.04 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isFocused)
        }
    }
}

struct PrototypeSearchGuideHeader: View {
    let guide: LiveTVSearchGuide?
    var airingCount: Int? = nil
    let subject: String
    @Binding var window: LiveTVSearchWindow
    let now: Date
    var showsWindow = true
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            let choices = LiveTVSearchWindow.choices.contains(window)
                ? LiveTVSearchWindow.choices : LiveTVSearchWindow.choices + [window]
            if showsWindow {
                PrototypeSearchMenu(
                    items: choices.map { (value: $0, title: $0.title) }, selection: $window,
                    accessibilityIdentifier: "live-tv-search-window")
            }
            summary
                .font(PlozzTypography.font(size: 21, weight: .regular))
                .lineLimit(1)
                .padding(.leading, 14)
                .foregroundStyle(palette.secondaryText)
                .accessibilityIdentifier("live-tv-search-guide-summary")
        }
    }


    @ViewBuilder
    private var summary: some View {
        let span = window.interval(at: now)
        if subject.isEmpty {
            EmptyView()
        } else if let guide, guide.isComplete {
            let count = airingCount ?? guide.channelIDs.count
            if count == 0 {
                Text("Nothing named \u{201C}\(subject)\u{201D} airs \(window.span(span))")
            } else {
                Text("\(count) channels air \u{201C}\(subject)\u{201D} \(window.span(span))")
            }
        } else {
            Text("Finding \u{201C}\(subject)\u{201D} in the guide")
        }
    }
}

extension LiveTVSearchPhrase {
    static func subject(of text: String) -> String {
        let name = LiveTVSearchPhrase(text).name
        guard !name.isEmpty,
              let range = text.range(of: name, options: [.caseInsensitive, .diacriticInsensitive]) else { return name }
        return String(text[range])
    }
}

extension LiveTVSearchWindow {
    var title: LocalizedStringResource {
        switch self {
        case .now: "Now"
        case let .hours(count): "Next \(count) hours"
        case .tonight: "Tonight"
        case .today: "Today"
        case .anyTime: "Any time"
        }
    }

    func span(_ span: DateInterval) -> Text {
        switch self {
        case .now: Text("now", comment: "Search guide summary: a programme airs now.")
        case .hours, .today:
            Text("until \(span.end, format: .dateTime.hour().minute())", comment: "Search guide summary: airs before a time.")
        case .tonight: Text("tonight", comment: "Search guide summary: a programme airs tonight.")
        case .anyTime: Text("in the guide", comment: "Search guide summary: a programme airs at some time in the guide.")
        }
    }
}

struct PrototypeSearchGuideUpdates: ViewModifier {
    let model: LiveTVModel
    let imports: LiveTVImportModel
    let query: String
    let window: LiveTVSearchWindow
    var includesNamedChannels = true

    func body(content: Content) -> some View {
        let request = Request(
            programs: LiveTVProgramSearchView.request(query: query, model: model, imports: imports), window: window,
            includesNamedChannels: includesNamedChannels)
        content
            .task(id: request) { await update(request) }
            .onDisappear { model.setSearchGuide(nil) }
    }

    private struct Request: Hashable {
        let programs: LiveTVProgramSearchRequest
        let window: LiveTVSearchWindow
        let includesNamedChannels: Bool

        func answers(_ guide: LiveTVSearchGuide?) -> Bool {
            guard let guide, guide.isComplete else { return false }
            return guide.query == programs.query && guide.window == window
        }
    }

    private func scoped(_ guide: LiveTVSearchGuide) -> LiveTVSearchGuide {
        var guide = guide
        guide.includesNamedChannels = includesNamedChannels
        guide.namedChannelIDs = includesNamedChannels && guide.isComplete ? model.visibleChannels.map(\.id) : []
        return guide
    }

    @MainActor
    private func update(_ request: Request) async {
        let query = request.programs.query
        guard !LiveTVSearchPhrase(query).readings.isEmpty else {
            model.setSearchGuide(nil)
            return
        }
        let interval = window.interval(at: model.now)
        if let current = model.searchGuide, request.answers(current),
           current.includesNamedChannels != request.includesNamedChannels {
            model.setSearchGuide(scoped(current))
            return
        }
        let refreshing = request.answers(model.searchGuide)
        let replacing = !refreshing && model.searchGuide?.isComplete == true
        if !refreshing, !replacing {
            model.setSearchGuide(scoped(LiveTVSearchGuide(pending: query, window: window, interval: interval)))
        }
        if replacing {
            do { try await LiveTVTimer.sleep(for: .milliseconds(250)) } catch { return }
        }
        guard !request.programs.channelIDs.isEmpty else {
            model.setSearchGuide(scoped(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now)))
            return
        }
        do {
            if refreshing, model.searchGuide?.channelIDs.isEmpty == false {
                try await LiveTVTimer.sleep(for: .milliseconds(1_500))
            }
            let programs = try await imports.searchPrograms(
                query: query, range: interval, limit: LiveTVProgramSearchResults.maximumLimit,
                allowedChannelIDs: request.programs.channelIDs, catalog: model)
            try Task.checkCancellation()
            let available = programs.filter { imports.isProgramSearchResultAvailable($0, catalog: model) }
            model.setSearchGuide(scoped(LiveTVSearchGuide(
                programs: available, query: query, window: window, interval: interval, now: model.now)))
        } catch {
            guard !Task.isCancelled, !refreshing else { return }
            model.setSearchGuide(scoped(LiveTVSearchGuide(programs: [], query: query, window: window, interval: interval, now: model.now)))
        }
    }
}

extension View {
    func searchGuideUpdates(
        model: LiveTVModel, imports: LiveTVImportModel, query: String, window: LiveTVSearchWindow,
        includesNamedChannels: Bool = true
    ) -> some View {
        modifier(PrototypeSearchGuideUpdates(
            model: model, imports: imports, query: query, window: window, includesNamedChannels: includesNamedChannels))
    }
}
#endif
