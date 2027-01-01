#if os(tvOS)
import CoreModels
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVGlassTagPicker: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    enum Control: Hashable { case save, delete, more, name, search }

    let model: LiveTVModel
    let size: CGSize
    let editingID: String?
    let onSave: (_ tagIDs: [String], _ name: String?) -> Bool
    let onDelete: (() -> Void)?
    let onBack: () -> Void

    @State private var draft: LiveTVGlassTagPickerDraft
    @State private var saveFailed = false
    @State private var query = ""
    @State private var isAskingForName = false
    @State private var isAskingForQuery = false
    @State private var alertText = ""
    @State private var isMoreOpen = false
    @FocusState private var focus: Control?
    @Environment(\.locale) private var locale

    init(
        model: LiveTVModel, size: CGSize, editingID: String?,
        onSave: @escaping ([String], String?) -> Bool, onDelete: (() -> Void)?, onBack: @escaping () -> Void
    ) {
        self.model = model
        self.size = size
        self.editingID = editingID
        self.onSave = onSave
        self.onDelete = onDelete
        self.onBack = onBack
        _draft = State(initialValue: LiveTVGlassTagPickerDraft(
            editing: model.favoriteFilterList.first { $0.id == editingID }, defaultTagIDs: model.favoriteFilterDefaultTagIDs))
    }

    var body: some View {
        let check = model.checkFavoriteFilter(tagIDs: draft.tagIDs, name: draft.name, editing: draft.editingID)
        let note = draft.note(
            check: check, matchingCount: draft.tagIDs.isEmpty ? 0 : model.matchingChannelCount(tagIDs: draft.tagIDs),
            saveFailed: saveFailed)
        let canSave = LiveTVGlassTagPickerDraft.canSave(check)
        ZStack(alignment: .topLeading) {
            titleRow(note: note, canSave: canSave)
                .offset(x: Metrics.padding, y: Metrics.padding)
            HStack(spacing: 0) {
                nameField.frame(width: Metrics.nameWidth, height: Metrics.chipHeight)
                Spacer(minLength: 0)
                searchField.frame(width: Metrics.searchWidth, height: Metrics.chipHeight)
            }
            .frame(width: size.width - 2 * Metrics.padding, height: Metrics.chipHeight)
            .focusSection()
            .offset(x: Metrics.padding, y: Metrics.fixedRowTop)
            LiveTVGlassTagSections(
                sections: model.filterTagSections(query: query, selectedTagIDs: draft.tagIDs), query: query, picked: Set(draft.tagIDs),
                toggle: { id in
                    saveFailed = false
                    draft.toggle(id)
                }
            )
            .frame(width: size.width, height: size.height - Metrics.fixedHeight)
            .focusSection()
            .offset(y: Metrics.fixedHeight)
            if isMoreOpen { moreMenu }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .liveTVGlassSurface(cornerRadius: Metrics.cornerRadius)
        .focusSection()
        .onExitCommand {
            TVBackConsumption.closePanel("tagPicker") {
                if isMoreOpen { isMoreOpen = false; focus = .more } else { onBack() }
            }
        }
        .alert("Name", isPresented: $isAskingForName) {
            TextField("Name", text: $alertText)
            Button("Done") { draft.name = alertText.trimmingCharacters(in: .whitespacesAndNewlines); saveFailed = false }
            Button("Use the Tags’ Name", role: .destructive) { draft.name = ""; saveFailed = false }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Search tags", isPresented: $isAskingForQuery) {
            TextField("Search tags", text: $alertText)
            Button("Find") { query = alertText.trimmingCharacters(in: .whitespacesAndNewlines) }
            Button("Clear", role: .destructive) { query = "" }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func titleRow(note: LiveTVGlassTagPickerNote, canSave: Bool) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 20) {
                Text(draft.title)
                    .font(PlozzTypography.font(size: Metrics.titleSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(note.resource(locale: locale))
                    .font(PlozzTypography.font(size: Metrics.noteSize, weight: .regular).monospacedDigit())
                    .foregroundStyle(LiveTVGlassInk.menuSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: .infinity)
            .padding(.trailing, 24)
            Button { isMoreOpen = true } label: { LiveTVGlassSheetButtonLabel(title: Text(verbatim: "···"), isRound: true) }
                .buttonStyle(LiveTVGlassButtonStyle())
                .focusEffectDisabled()
                .focused($focus, equals: .more)
                .accessibilityLabel(Text("More"))
                .padding(.trailing, Metrics.spacing)
            if onDelete != nil {
                Button { onDelete?() } label: { LiveTVGlassSheetButtonLabel(title: Text("Delete")) }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
                    .focused($focus, equals: .delete)
                    .padding(.trailing, Metrics.spacing)
            }
            Button { if canSave { saveFailed = !onSave(draft.tagIDs, draft.name) } } label: {
                LiveTVGlassSheetButtonLabel(title: Text("Save"), isPrimary: canSave, isDisabled: !canSave)
            }
            .buttonStyle(LiveTVGlassButtonStyle())
            .focusEffectDisabled()
            .focused($focus, equals: .save)
        }
        .frame(width: size.width - 2 * Metrics.padding, height: Metrics.chipHeight, alignment: .leading)
        .offset(y: -2)
        .focusSection()
    }

    private var nameField: some View {
        Button {
            alertText = draft.displayName
            isAskingForName = true
        } label: {
            LiveTVGlassSheetFieldLabel(
                text: draft.displayName, isPlaceholder: draft.name.isEmpty, placeholder: "Name", symbol: .pencil)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .name)
        .onMoveCommand { if $0 == .up { focus = .save } }
        .accessibilityLabel(Text("Name"))
        .accessibilityValue(draft.displayName)
    }

    private var searchField: some View {
        Button {
            alertText = query
            isAskingForQuery = true
        } label: {
            LiveTVGlassSheetFieldLabel(text: query, isPlaceholder: query.isEmpty, placeholder: "Search tags", symbol: .search)
        }
        .buttonStyle(LiveTVGlassButtonStyle())
        .focusEffectDisabled()
        .focused($focus, equals: .search)
        .onMoveCommand { if $0 == .up { focus = .save } }
        .accessibilityLabel(Text("Search tags"))
        .accessibilityValue(query)
    }

    private var moreMenu: some View {
        let rows = LiveTVGlassTagMoreMenu.rows(draft: draft, model: model, locale: locale)
        return VStack(spacing: 0) {
            ForEach(rows) { row in
                Button { perform(row) } label: { LiveTVGlassTagMoreRowLabel(row: row) }
                    .buttonStyle(LiveTVGlassButtonStyle())
                    .focusEffectDisabled()
            }
        }
        .padding(10)
        .frame(width: Metrics.moreMenuWidth)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(red: 30 / 255, green: 30 / 255, blue: 33 / 255)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 20)
        .focusSection()
        .offset(x: size.width - Metrics.padding - Metrics.moreMenuWidth, y: Metrics.padding - 2 + Metrics.chipHeight + 12)
    }

    private func perform(_ row: LiveTVGlassTagMoreMenu.Row) {
        guard row.isEnabled else { return }
        switch row.kind {
        case .saveDefault: _ = model.saveFavoriteFilterDefault(tagIDs: draft.tagIDs)
        case .restoreDefault: draft.replaceTags(model.favoriteFilterDefaultTagIDs)
        }
        saveFailed = false
        isMoreOpen = false
        focus = .more
    }
}

private struct LiveTVGlassTagMoreRowLabel: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    let row: LiveTVGlassTagMoreMenu.Row
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.title).font(PlozzTypography.font(size: Metrics.fontSize, weight: .semibold))
            Text(row.subtitle).font(PlozzTypography.font(size: 21, weight: .regular)).lineLimit(1)
                .foregroundStyle(isFocused ? Color.black.opacity(0.5) : Color.white.opacity(row.isEnabled ? 0.6 : 0.36))
        }
        .foregroundStyle(isFocused ? Color.black.opacity(row.isEnabled ? 1 : 0.4) : Color.white.opacity(row.isEnabled ? 1 : 0.36))
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, minHeight: Metrics.moreRowHeight, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(isFocused ? Color.white : .clear))
    }
}

struct LiveTVGlassSheetButtonLabel: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    let title: Text
    var isRound = false
    var isPrimary = false
    var isDisabled = false
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        title
            .font(PlozzTypography.font(size: Metrics.fontSize, weight: isRound ? .heavy : .semibold))
            .tracking(isRound ? Metrics.fontSize * 0.06 : 0)
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, isRound ? 0 : Metrics.buttonPadding)
            .frame(width: isRound ? Metrics.chipHeight : nil, height: Metrics.chipHeight)
            .background(shape.fill(fill))
    }

    private var shape: some Shape {
        isFocused ? AnyShape(RoundedRectangle(cornerRadius: Metrics.fontSize * 0.55, style: .continuous)) : AnyShape(Capsule())
    }

    private var fill: Color {
        if isFocused { return .white }
        if isDisabled { return .white.opacity(0.06) }
        return isPrimary ? .white : .white.opacity(0.11)
    }

    private var ink: Color {
        if isFocused { return isDisabled ? Color.black.opacity(0.4) : LiveTVGlassInk.focusedInk }
        if isDisabled { return .white.opacity(0.36) }
        return isPrimary ? LiveTVGlassInk.focusedInk : .white.opacity(0.82)
    }
}

struct LiveTVGlassSheetFieldLabel: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    let text: String
    let isPlaceholder: Bool
    let placeholder: LocalizedStringResource
    let symbol: LiveTVGlassQuickMenuGlyph
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: 12) {
            LiveTVGlassMockupShape(glyph: symbol)
                .stroke(style: StrokeStyle(lineWidth: Metrics.fontSize * 1.7 / 24, lineCap: .round, lineJoin: .round))
                .frame(width: Metrics.fontSize, height: Metrics.fontSize)
            (text.isEmpty ? Text(placeholder) : Text(verbatim: text))
                .font(PlozzTypography.font(size: Metrics.fontSize, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(textInk)
        }
        .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : Color.white.opacity(0.9))
        .padding(.horizontal, Metrics.fontSize * 0.9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(shape.fill(isFocused ? Color.white : Color.white.opacity(0.11)))
    }

    private var textInk: Color {
        isPlaceholder ? (isFocused ? Color.black.opacity(0.5) : Color.white.opacity(0.36)) : (isFocused ? LiveTVGlassInk.focusedInk : .white)
    }

    private var shape: some Shape {
        isFocused ? AnyShape(RoundedRectangle(cornerRadius: Metrics.fontSize * 0.55, style: .continuous)) : AnyShape(Capsule())
    }
}

private struct LiveTVGlassTagSections: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    let sections: [LiveTVFilterTagSection]
    let query: String
    let picked: Set<String>
    let toggle: (String) -> Void

    @FocusState private var focusedKey: String?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                    HStack(alignment: .top, spacing: 0) {
                        Text(section.title)
                            .font(PlozzTypography.font(size: Metrics.labelSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(2)
                            .frame(width: Metrics.labelColumn - Metrics.tagPadding, height: Metrics.chipHeight, alignment: .leading)
                        LiveTVGlassFlowLayout(spacing: Metrics.tagGap) {
                            ForEach(section.tags, id: \.tag.id) { choice in
                                Button { toggle(choice.tag.id) } label: {
                                    LiveTVGlassTagWordLabel(title: choice.tag.title, query: query, isPicked: picked.contains(choice.tag.id))
                                }
                                .buttonStyle(LiveTVGlassButtonStyle())
                                .focusEffectDisabled()
                                .focused($focusedKey, equals: Self.key(section, choice))
                                .accessibilityAddTraits(picked.contains(choice.tag.id) ? .isSelected : [])
                            }
                        }
                        .padding(.trailing, -Metrics.tagPadding)
                    }
                    .padding(.top, index == 0 ? 0 : Metrics.sectionGap)
                    .overlay(alignment: .top) {
                        if index > 0 {
                            Rectangle().fill(.white.opacity(0.1)).frame(height: 1).offset(y: Metrics.sectionGap / 2)
                        }
                    }
                }
                if sections.isEmpty {
                    Text("No tags match “\(query)”")
                        .font(PlozzTypography.font(size: Metrics.noteSize, weight: .regular))
                        .foregroundStyle(.white.opacity(0.36))
                        .frame(height: Metrics.chipHeight, alignment: .leading)
                }
            }
            .padding(.horizontal, Metrics.padding)
            .padding(.top, 10)
            .padding(.bottom, Metrics.bottomFade)
        }
        .mask(alignment: .top) {
            VStack(spacing: 0) {
                Rectangle().fill(.black)
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Metrics.bottomFade)
            }
        }
        .onAppear {
            if focusedKey == nil, let section = sections.first, let first = section.tags.first {
                focusedKey = Self.key(section, first)
            }
        }
    }

    private static func key(_ section: LiveTVFilterTagSection, _ choice: LiveTVFilterTagChoice) -> String {
        "\(section.id):\(choice.tag.id)"
    }
}

struct LiveTVGlassTagWordLabel: View {
    typealias Metrics = LiveTVGlassTagSheetMetrics

    let title: String
    let query: String
    let isPicked: Bool
    var count: String? = nil
    var trailingSymbol: String? = nil
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        HStack(spacing: Metrics.fontSize * 0.4) {
            if isPicked {
                Image(systemName: "checkmark")
                    .font(PlozzTypography.font(size: Metrics.fontSize * 0.75, weight: .bold))
                    .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk : LiveTVGlassInk.selectedCheck)
            }
            text
            if let count {
                Text(count)
                    .font(PlozzTypography.font(size: Metrics.fontSize, weight: .medium).monospacedDigit())
                    .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk.opacity(0.55) : Color.white.opacity(0.45))
            }
            if let trailingSymbol {
                Image(systemName: trailingSymbol)
                    .font(PlozzTypography.font(size: Metrics.fontSize * 0.7, weight: .regular))
                    .foregroundStyle(isFocused ? LiveTVGlassInk.focusedInk.opacity(0.55) : Color.white.opacity(0.45))
            }
        }
        .font(PlozzTypography.font(size: Metrics.fontSize, weight: .semibold))
        .lineLimit(1)
        .padding(.horizontal, Metrics.tagPadding)
        .frame(height: Metrics.chipHeight)
        .background(RoundedRectangle(cornerRadius: Metrics.fontSize * 0.55, style: .continuous).fill(isFocused ? Color.white : .clear))
    }

    private var ink: Color {
        if isFocused { return LiveTVGlassInk.focusedInk }
        return isPicked ? .white : .white.opacity(0.82)
    }

    private var text: Text {
        let parts = LiveTVGlassTagHighlight.parts(of: title, query: query)
        guard let match = parts.match else { return Text(title).foregroundStyle(ink) }
        let quiet = ink.opacity(0.6)
        return Text(parts.before).foregroundStyle(quiet) + Text(match).foregroundStyle(ink) + Text(parts.after).foregroundStyle(quiet)
    }
}

struct LiveTVGlassFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat? = nil

    static func frames(
        for sizes: [CGSize], width: CGFloat, spacing: CGFloat, lineSpacing: CGFloat? = nil
    ) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for size in sizes {
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + (lineSpacing ?? spacing)
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return (frames, y + lineHeight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let result = Self.frames(for: subviews.map { $0.sizeThatFits(.unspecified) }, width: width, spacing: spacing, lineSpacing: lineSpacing)
        let used = result.frames.map(\.maxX).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: result.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = Self.frames(for: subviews.map { $0.sizeThatFits(.unspecified) }, width: bounds.width, spacing: spacing, lineSpacing: lineSpacing)
        for (subview, frame) in zip(subviews, result.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
#endif
