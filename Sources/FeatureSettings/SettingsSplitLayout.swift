#if canImport(SwiftUI)
import SwiftUI
import CoreUI

/// Shared metrics for the Settings detail panes so spacing is consistent (and
/// tunable in one place) across every feature form.
enum SettingsMetrics {
    /// Legacy split panes and workspace forms share the same control-group spacing.
    #if os(tvOS)
    static let sectionSpacing = SettingsFormMetrics.controlSpacing
    #else
    static let sectionSpacing: CGFloat = 80
    #endif
}

/// One row in a Settings master/detail split. The left list shows the row's
/// `title`; focusing it live-updates the right detail pane, which renders the
/// row's `description` and the row's existing `detail` control.
///
/// `id` is stable so focus survives sub-rows inserting/removing (a per-type
/// toggle revealing Movies/TV/Anime). Set `indented` for those revealed
/// children so they read as nested under their parent toggle.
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
    /// Pre-built so a row can carry either localized app copy or verbatim
    /// provider content, without the render site having to know which. See the
    /// two initialisers.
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

    /// A row whose label is app COPY — the common case.
    ///
    /// `LocalizedStringResource` rather than `String` because `Text(aString)`
    /// renders verbatim: copy typed as `String` is invisible to both the catalog
    /// and the compiler's string extraction, so it would silently stay English
    /// forever. Literals still work unchanged at the call site.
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

    /// A row labelled with provider CONTENT — a server name, library name, user
    /// name. Deliberately a separate spelling: translating it would be wrong, and
    /// making that explicit stops content drifting into the catalog.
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

/// A native tvOS master/detail layout for Level-2 settings pages.
///
/// LEFT (master): a focusable vertical list of setting *names* under a
/// single page header. The list owns focus; moving focus up/down
/// **live-updates** the detail pane via `selectedRowID`.
///
/// RIGHT (detail): a `.focusSection()` pane showing the focused row's
/// description and its existing control (a `SettingsOptionPicker`, `Toggle`,
/// language `Menu`, …). Press **right** (or Select) to move focus into the
/// control; **left / Menu** returns to the list. This mirrors Apple's own
/// Settings/Music master-detail choreography on tvOS.
///
/// Rows remain flat unless a caller explicitly supplies `sectionStart` headings
/// or dividers. These are non-focusable; row IDs still own selection and restoration.
/// To group controls within a detail pane, use `SettingsDetailGroup`.
///
/// `rows` is expected to be a *computed* value in the host page, so flipping a
/// toggle in the detail pane recomputes the list on the next render.
struct SettingsSplitLayout: View {
    /// The page's own name (matches the parent nav row that opened it, e.g.
    /// "Appearance") — shown as the single header atop the left list.
    let title: LocalizedStringResource
    let rows: [SettingsSplitRow]

    /// Optional external selection for a split page that must survive its view
    /// being re-hosted. Most pages use local state; Appearance injects the
    /// SettingsNavigationModel-backed value because changing navigation style
    /// replaces the surrounding shell while this page is open.
    private let externalSelectedRowID: Binding<String?>?
    @State private var localSelectedRowID: String?
    @FocusState private var focusedRow: String?
    /// Scopes the master list so the selected row can be its *preferred* default
    /// focus. Pressing left out of the detail pane (or returning from a pushed
    /// page) then lands back on the row the user came in from, rather than the
    /// geometrically-nearest row.
    @Namespace private var masterScope
    /// True while focus lives in the detail pane. While set, every master row
    /// *except* the selected one is pulled out of the focus order — so a
    /// left-press out of a control has exactly one place to land (the row you
    /// came in from), with no geometrically-nearer row to steal it.
    @State private var focusInDetail = false
    @State private var detailNavigation = SettingsDetailNavigation()
    /// During a shell re-host, only the persisted row is focusable. tvOS otherwise
    /// lands briefly on the first row, then overrides our focus request and writes
    /// "language" over the saved "navigation" selection.
    @State private var isRestoringExternalFocus: Bool
    /// Only the newest asynchronous restore may close the gate. A transient
    /// wrong-row focus can schedule a replacement while the first task is yielded.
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
        // Never read the external observable binding in init. Doing so happens
        // inside the parent's body and subscribes that parent to every focus-driven
        // selection change, rebuilding all of its row descriptors per keypress.
        // External mode never uses this fallback; local mode starts empty as before.
        self._localSelectedRowID = State(initialValue: nil)
        // Binding presence is stable metadata and does not read its observable
        // value, so this avoids the parent-observation bug fixed earlier.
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

    /// The row currently mirrored in the detail pane. Falls back to the first
    /// row so the pane is never blank (e.g. before first focus, or right after
    /// the selected row was removed).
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
                    // Generous top inset so the nav list starts level with the
                    // detail panel's content (which the panel pads down to match),
                    // even though the panel itself now runs full height.
                    .padding(.top, 26)

                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.leading, PlozzTheme.Metrics.screenPadding)
        }
        // A pushed split page must own its background. Native sidebar can re-host
        // the active destination when navigation style changes; relying on the
        // Settings root behind it left the master column transparent, exposing the
        // root Settings page underneath while the detail material stayed intact.
        .background { SettingsPageBackground() }
        .ignoresSafeArea(edges: .trailing)
        .onAppear {
            if selectedRowID == nil { selectedRowID = allRowIDs.first }
            restoreExternalFocusIfNeeded()
        }
        // If the selected row vanished (a revealed sub-row was hidden again),
        // fall back to the first row so the pane keeps showing something valid.
        .onChange(of: allRowIDs) { _, ids in
            if let selected = selectedRowID, !ids.contains(selected) {
                selectedRowID = ids.first
            }
        }
        .onChange(of: selectedRowID) { _, _ in
            detailNavigation.reset()
        }
        .onDisappear {
            // Invalidate any delayed restoration owned by this view instance.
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
        // Moving focus up/down the list drives the live preview on the right.
        // When focus leaves the list it has gone into the detail pane: park the
        // list (so the only way back is the row we came from). When it returns,
        // unpark and resume the live preview.
        .onChange(of: focusedRow) { _, newID in
            // A real master-row focus always means focus left the detail pane,
            // including during restoration. Do this before the restoration gate:
            // the gate suppresses only the transient selection write, not the
            // focus-region state change.
            if newID != nil { focusInDetail = false }
            if isRestoringExternalFocus {
                if newID == nil {
                    // A real move into the detail pane wins over restoration.
                    // Cancel the pending release task and preserve normal left-back
                    // focus behavior.
                    focusRestoreGeneration &+= 1
                    isRestoringExternalFocus = false
                    focusInDetail = true
                } else if newID != selectedRowID {
                    // A focus update already in flight may report the first row
                    // once. It is now disabled, so ask the engine to resolve again
                    // against the sole eligible saved row.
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

    /// Forces tvOS to honour the externally persisted row after a shell swap.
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
            // Keep every sibling ineligible across UIKit's delayed relocation,
            // then reassert once using the same proven focus timing as
            // NowPlayingView. This is bounded: after 250ms the list always unlocks.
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
            // Tapping a row just pins it as the live selection; press right to
            // drill focus into its control in the detail pane. A tap is NOT a
            // focus-section flip, so animating the detail cross-fade here is safe
            // (unlike the focus-driven path, which must stay instant — see the
            // detail pane's note on the removed `.animation(value: selectedRowID)`).
            withAnimation(.easeInOut(duration: 0.18)) { selectedRowID = row.id }
        } label: {
            SettingsMasterRowLabel(row: row, isSelected: selectedRowID == row.id)
        }
        .buttonStyle(SettingsFocusButtonStyle())
        .accessibilityIdentifier("settings-master-\(row.id)")
        // While editing OR restoring after a shell swap, take every other row out
        // of the focus order. Focus restoration must be solved by controlling
        // eligibility, not by racing tvOS after it lands on Language.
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
        // Full-height detail panel, separated from the master list by a single
        // left-edge divider instead of an enclosing card border. The fill + divider
        // ignore the vertical safe area so the panel reaches the very top and bottom
        // of the page; the scrolling content stays within the safe-area frame.
        .background(alignment: .leading) {
            ZStack(alignment: .leading) {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1)
            }
            .ignoresSafeArea(edges: .vertical)
        }
        // The detail pane's Text/description views are REPLACED whenever
        // `selectedRowID` changes — and that changes as focus moves in the master
        // list (see `onChange(of: focusedRow)`). Animating that hierarchy swap on
        // a focus-driven change is the tvOS focus-flip crash pattern
        // (`-[…LocalizedTextStorage setToViewXFlippedScreenShot:]`): the focus
        // engine snapshots views for its flip while SwiftUI is tearing down/re-
        // inserting the animated Text, freeing a view UIKit still references.
        // So the detail pane updates INSTANTLY as focus moves (no `.animation`
        // here). A tap that pins a row still animates via its `withAnimation`.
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

/// One left-list row. Adds a trailing chevron (it always drills into a control)
/// and a *persistent* accent selection treatment so the row mirrored in the
/// detail pane stays visibly marked even while focus is over in the detail
/// (where the user is editing its control). The white inverted focus card takes
/// over the moment the row itself is focused, so selection and focus never
/// fight: chevroned text-rows on the left read as navigation, switch/pill
/// controls on the right read as controls.
private struct SettingsMasterRowLabel: View {
    let row: SettingsSplitRow
    let isSelected: Bool
    @Environment(\.settingsRowIsFocused) private var isFocused
    @Environment(\.themePalette) private var palette

    /// Accent selection only shows when this row is the live selection AND the
    /// list does not currently hold focus (focus is in the detail pane).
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

/// A master switch that gates a group of dependent controls inside a single
/// detail pane — the iOS "form section" idiom. The switch sits on top; flipping
/// it on reveals an optional uppercase subhead and the `content` (e.g. the
/// per-content-type Movies / TV Shows / Anime rows) directly beneath it.
///
/// This replaces dynamically inserting indented child rows into the *master*
/// list (which made the left index feel unstable and mis-indented). Children
/// now live where they belong — inside their parent setting's detail — and the
/// master list keeps one stable row per setting.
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

/// A headed group of related controls *inside* a single detail pane: a bold
/// heading, optional helper text, then its control(s) stacked beneath. This is
/// how a feature that owns several controls (e.g. Hero: Sources, Items,
/// Auto-Advance) keeps them together in ONE master row's detail — instead of
/// scattering them as separate (or indented) rows in the master list. The
/// master list then stays one clean row per feature.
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
