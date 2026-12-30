#if canImport(SwiftUI)
import SwiftUI
import CoreUI

enum SettingsMetrics {
    #if os(tvOS)
    static let sectionSpacing = SettingsFormMetrics.controlSpacing
    #else
    static let sectionSpacing: CGFloat = 80
    #endif
}

struct SettingsSplitRow: Identifiable {
    enum Presentation {
        case inline
        case compactRow
        case labeledControl
        case page
    }
    enum SectionStart {
        case heading(Text)
        case divider
    }

    let id: String
    let title: Text
    let description: Text?
    let indented: Bool
    let sectionStart: SectionStart?
    let subpage: SettingsDetailSubpage?
    let detail: () -> AnyView
    var presentation: Presentation = .inline
    var route: SettingsRoute?
    var summary: Text?
    var leadingIcon: AnyView?
    var childRows: (() -> [SettingsSplitRow])?
    var hasGroupedContent = false
    var hasIllustratedContent = false
    var descriptionAccessory: AnyView?

    func descriptionAccessory(_ accessory: () -> AnyView?) -> Self {
        var row = self
        row.descriptionAccessory = accessory()
        return row
    }

    func illustratedContent() -> Self {
        var row = self
        row.hasIllustratedContent = true
        return row
    }

    func groupedContent() -> Self {
        var row = self
        row.hasGroupedContent = true
        return row
    }

    static func page(
        id: String, title: LocalizedStringResource,
        rows: @escaping () -> [SettingsSplitRow]
    ) -> Self {
        var row = Self(id: id, title: title) { EmptyView() }
        row.presentation = .page
        row.childRows = rows
        return row
    }

    func page(summary: Text? = nil) -> Self {
        var row = self
        row.presentation = .page
        row.summary = summary
        return row
    }

    func compactRow() -> Self {
        var row = self
        row.presentation = .compactRow
        return row
    }

    func labeledControl() -> Self {
        var row = self
        row.presentation = .labeledControl
        return row
    }

    func destination(_ route: SettingsRoute) -> Self {
        var row = self
        row.route = route
        return row
    }

    init<Detail: View>(
        id: String,
        title: LocalizedStringResource,
        description: LocalizedStringResource? = nil,
        sectionStart: SectionStart? = nil,
        indented: Bool = false,
        subpage: SettingsDetailSubpage? = nil,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.init(id: id,
                  title: Text(title),
                  description: description.map(Text.init),
                  sectionStart: sectionStart,
                  indented: indented,
                  subpage: subpage,
                  detail: detail)
    }

    init<Detail: View>(
        id: String,
        verbatimTitle: String,
        description: LocalizedStringResource? = nil,
        sectionStart: SectionStart? = nil,
        indented: Bool = false,
        subpage: SettingsDetailSubpage? = nil,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.init(id: id,
                  title: Text(verbatim: verbatimTitle),
                  description: description.map(Text.init),
                  sectionStart: sectionStart,
                  indented: indented,
                  subpage: subpage,
                  detail: detail)
    }

    private init<Detail: View>(
        id: String,
        title: Text,
        description: Text?,
        sectionStart: SectionStart?,
        indented: Bool,
        subpage: SettingsDetailSubpage?,
        @ViewBuilder detail: @escaping () -> Detail
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.indented = indented
        self.sectionStart = sectionStart
        self.subpage = subpage
        self.detail = { AnyView(detail()) }
    }
}

struct SettingsRowDescription: View {
    let text: Text
    var accessory: AnyView?

    var body: some View {
        if let accessory {
            HStack(alignment: .center, spacing: 16) {
                text
                    .settingsHelperText()
                    .fixedSize(horizontal: false, vertical: true)
                accessory
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .tvOSFocusSection()
        } else {
            text
                .settingsHelperText()
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsSplitLayout: View {
    let title: LocalizedStringResource
    let rows: [SettingsSplitRow]

    private let externalSelectedRowID: Binding<String?>?
    @State private var localSelectedRowID: String?
    @FocusState private var focusedRow: String?
    @Namespace private var masterScope
    @State private var focusInDetail = false
    @State private var detailNavigation = SettingsDetailNavigation()
    /// While the shell is replaced, tvOS can focus the first row and overwrite the saved
    /// selection unless only the saved row is eligible.
    @State private var isRestoringExternalFocus: Bool
    @State private var focusRestoreGeneration = 0
    #if os(tvOS)
    @Environment(\.resetFocus) private var resetFocus
    @Environment(\.settingsInWorkspace) private var inWorkspace
    #endif

    init(
        title: LocalizedStringResource,
        rows: [SettingsSplitRow],
        selection: Binding<String?>? = nil
    ) {
        self.title = title
        self.rows = rows
        self.externalSelectedRowID = selection
        // Reading the binding's value in init subscribes the parent to every focus change
        // and rebuilds all rows on each keypress.
        self._localSelectedRowID = State(initialValue: nil)
        self._isRestoringExternalFocus = State(initialValue: selection != nil)
    }

    private var selectedRowID: String? {
        get { externalSelectedRowID?.wrappedValue ?? localSelectedRowID }
        nonmutating set {
            if let externalSelectedRowID {
                externalSelectedRowID.wrappedValue = newValue
            } else {
                localSelectedRowID = newValue
            }
        }
    }

    private var allRows: [SettingsSplitRow] { rows }
    private var allRowIDs: [String] { allRows.map(\.id) }

    private var selectedRow: SettingsSplitRow? {
        allRows.first { $0.id == selectedRowID } ?? allRows.first
    }

    var body: some View {
        #if os(tvOS)
        if inWorkspace {
            SettingsFormLayout(title: Text(title), rows: rows)
        } else {
            legacyBody
        }
        #else
        legacyBody
        #endif
    }

    private var legacyBody: some View {
        GeometryReader { geo in
            HStack(alignment: .top, spacing: 60) {
                masterList
                    .frame(width: max(280, geo.size.width * 0.40 - 160), alignment: .leading)
                    .padding(.top, 26)

                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.leading, PlozzTheme.Metrics.screenPadding)
        }
        // Changing navigation style can rehost this page over the Settings root, which
        // shows through a transparent master column.
        .background { SettingsPageBackground() }
        .ignoresSafeArea(edges: .trailing)
        .onAppear {
            if selectedRowID == nil { selectedRowID = allRowIDs.first }
            restoreExternalFocusIfNeeded()
        }
        .onChange(of: allRowIDs) { _, ids in
            if let selected = selectedRowID, !ids.contains(selected) {
                selectedRowID = ids.first
            }
        }
        .onChange(of: selectedRowID) { _, _ in
            detailNavigation.reset()
        }
        .onDisappear {
            focusRestoreGeneration &+= 1
            isRestoringExternalFocus = false
        }
    }

    // MARK: - Master list (left)

    private var masterList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)

                ForEach(rows) { row in
                    switch row.sectionStart {
                    case .heading(let title)?:
                        title
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.top, 18)
                            .padding(.bottom, 4)
                            .accessibilityAddTraits(.isHeader)
                    case .divider?:
                        Divider().padding(.vertical, 12)
                    case nil:
                        EmptyView()
                    }
                    masterRow(row)
                        .focused($focusedRow, equals: row.id)
                        .tvOSPrefersDefaultFocus(selectedRowID == row.id, in: masterScope)
                        .id(row.id)
                }
            }
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
        .onChange(of: focusedRow) { _, newID in
            if newID != nil { focusInDetail = false }
            if isRestoringExternalFocus {
                if newID == nil {
                    focusRestoreGeneration &+= 1
                    isRestoringExternalFocus = false
                    focusInDetail = true
                } else if newID != selectedRowID {
                    #if os(tvOS)
                    resetFocus(in: masterScope)
                    #endif
                }
                return
            }
            if let newID {
                selectedRowID = newID
            } else {
                focusInDetail = true
            }
        }
        .tvOSFocusScope(masterScope)
        .tvOSFocusSection()
    }

    private func restoreExternalFocusIfNeeded() {
        guard externalSelectedRowID != nil,
              let selectedRowID,
              allRowIDs.contains(selectedRowID) else {
            isRestoringExternalFocus = false
            return
        }
        #if os(tvOS)
        focusRestoreGeneration &+= 1
        let generation = focusRestoreGeneration
        isRestoringExternalFocus = true
        Task { @MainActor in
            await Task.yield()
            guard generation == focusRestoreGeneration else { return }
            resetFocus(in: masterScope)
            try? await Task.sleep(for: .milliseconds(60))
            guard generation == focusRestoreGeneration else { return }
            resetFocus(in: masterScope)
            try? await Task.sleep(for: .milliseconds(190))
            guard generation == focusRestoreGeneration else { return }
            isRestoringExternalFocus = false
        }
        #else
        isRestoringExternalFocus = false
        #endif
    }

    private func masterRow(_ row: SettingsSplitRow) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { selectedRowID = row.id }
        } label: {
            SettingsMasterRowLabel(row: row, isSelected: selectedRowID == row.id)
        }
        .buttonStyle(SettingsFocusButtonStyle())
        .accessibilityIdentifier("settings-master-\(row.id)")
        .disabled(
            detailNavigation.awaitingFocus
                || (focusInDetail || isRestoringExternalFocus)
                && selectedRowID != row.id
        )
    }

    // MARK: - Detail pane (right)

    private var detailPane: some View {
        Group {
            if let row = selectedRow {
                if let subpage = row.subpage {
                    SettingsDetailPages(navigation: detailNavigation) {
                        SettingsDetailContent(row: row)
                    } detail: {
                        subpage.content()
                    }
                    .id(row.id)
                } else {
                    SettingsDetailContent(row: row)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .leading) {
            ZStack(alignment: .leading) {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
            }
            .ignoresSafeArea(edges: .vertical)
        }
        // Keep focus-driven detail changes instant. Animating the text replacement can free
        // a view while tvOS is taking its focus snapshot, causing a crash.
        .tvOSFocusSection()
    }
}

struct SettingsDetailSubpage {
    let content: () -> AnyView

    init<Content: View>(@ViewBuilder content: @escaping () -> Content) {
        self.content = { AnyView(content()) }
    }
}

private struct SettingsDetailContent: View {
    let row: SettingsSplitRow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 44) {
                VStack(alignment: .leading, spacing: 12) {
                    row.title.settingsFeatureTitle()
                    if let description = row.description {
                        SettingsRowDescription(text: description, accessory: row.descriptionAccessory)
                    }
                }
                row.detail()
                    .toggleStyle(SettingsSwitchToggleStyle())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 56)
            .padding(.bottom, 48)
            .padding(.leading, 80)
            .padding(.trailing, 120)
        }
    }
}

private struct SettingsMasterRowLabel: View {
    let row: SettingsSplitRow
    let isSelected: Bool
    @Environment(\.settingsRowIsFocused) private var isFocused
    @Environment(\.themePalette) private var palette

    private var showSelection: Bool { isSelected && !isFocused }

    var body: some View {
        HStack(spacing: 14) {
            if row.indented {
                Rectangle()
                    .fill(Color.clear)
                    .frame(width: 26)
            }
            row.leadingIcon
            row.title
                .font(SettingsRowMetrics.titleFont)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 12)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(showSelection ? palette.accent.opacity(0.16) : Color.clear)
        )
        .overlay(alignment: .leading) {
            if showSelection {
                Capsule(style: .continuous)
                    .fill(palette.accent)
                    .frame(width: 4, height: 24)
            }
        }
        .contentShape(Rectangle())
    }
}

struct SettingsRevealSection<Content: View>: View {
    @Binding var isOn: Bool
    let masterLabel: LocalizedStringResource
    var revealedHeader: LocalizedStringResource? = nil
    var searchAnchorID: String? = nil
    var searchFallbacks: [String] = []
    @ViewBuilder var content: () -> Content

    var body: some View {
        SettingsControlRows(nonTVSpacing: 20) {
            masterToggle

            if isOn {
                VStack(alignment: .leading, spacing: 16) {
                    if let revealedHeader {
                        Text(revealedHeader)
                            .settingsSectionHeader()
                            .padding(.top, 4)
                    }
                    SettingsControlRows(nonTVSpacing: 16, content: content)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.22), value: isOn)
    }

    @ViewBuilder
    private var masterToggle: some View {
        let toggle = Toggle(isOn: $isOn) { Text(masterLabel) }
        if let searchAnchorID {
            toggle.settingsSearchAnchor(searchAnchorID, fallbackFor: searchFallbacks)
        } else {
            toggle
        }
    }
}

struct SettingsDetailGroup<Content: View>: View {
    let title: LocalizedStringResource
    var description: LocalizedStringResource? = nil
    var illustrated = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .settingsSectionHeader()
                #if os(tvOS)
                .padding(.horizontal, SettingsFormMetrics.headingInset)
                #endif
            if let description {
                Text(description)
                    .settingsSectionDescription()
                    .fixedSize(horizontal: false, vertical: true)
                    #if os(tvOS)
                    .padding(.horizontal, SettingsFormMetrics.headingInset)
                    #endif
            }
            #if os(tvOS)
            SettingsControlGroup(illustrated: illustrated, content: content)
            #else
            content().padding(.top, 4)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
