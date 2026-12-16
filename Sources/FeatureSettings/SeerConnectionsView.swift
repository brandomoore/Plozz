#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SeerService
import SwiftUI
import UIKit

struct SeerSettingsPage<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if os(iOS)
        SettingsPageScroll {
            content
                .frame(maxWidth: 720, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
        #else
        ScrollView {
            content
                .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(PlozzTheme.Metrics.screenPadding)
        }
        .scrollClipDisabled()
        #endif
    }
}

public struct SeerConnectionsView: View {
    let seer: SeerService
    public init(seer: SeerService) { self.seer = seer }

    public var body: some View {
        #if os(iOS)
        List { SeerConnectionsContent(seer: seer) }
            .settingsPageSurface()
            .navigationTitle(Text(verbatim: "Seerr"))
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                SettingsPageHeader(verbatim: "Seerr")
                SeerConnectionsContent(seer: seer)
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(PlozzTheme.Metrics.screenPadding)
        }
        .scrollClipDisabled()
        #endif
    }
}

struct SeerConnectionsContent: View {
    let seer: SeerService
    @State private var adding = false
    @State private var reconnectID: UUID?
    @State private var editing: SeerAccountConnection?
    @State private var statusRetryID = UUID()

    var body: some View {
        if let message = seer.storageFailure {
            Text(message).foregroundStyle(.red)
        }
        if seer.profileConnections.connections.isEmpty {
            SeerSignInForm(seer: seer)
                #if os(iOS)
                .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                #endif
        } else {
            SettingsSectionGroup("Accounts") {
                ForEach(seer.profileConnections.connections) { connection in
                    Button {
                        editing = connection
                    } label: {
                        HStack {
                            SeerConnectionLabel(connection: connection)
                            Spacer()
                            if seer.profileConnections.selected?.id == connection.id {
                                Image(systemName: "checkmark").accessibilityLabel(Text("Selected"))
                            }
                            Image(systemName: "chevron.right").accessibilityHidden(true)
                        }
                    }
                    .settingsActionRow()
                }
                if case let .failed(message) = seer.phase {
                    Text(message).foregroundStyle(.red)
                    Button("Try again") { statusRetryID = UUID() }
                        .settingsActionRow()
                    Button("Edit connection") { reconnectID = seer.profileConnections.selected?.id; adding = true }
                        .settingsActionRow()
                }
                Button("Add account") { reconnectID = nil; adding = true }.settingsActionRow()
            }
            .sheet(isPresented: $adding) {
                SeerAccountEditor(seer: seer, replacing: reconnectID)
            }
            .sheet(item: $editing) { connection in
                SeerConnectionDetail(seer: seer, connectionID: connection.id)
            }
            .onChange(of: seer.activeProfileID) { adding = false; editing = nil }
            .task(id: [seer.connectionRevision, statusRetryID]) { await seer.refreshStatus() }
            .modifier(SeerRequestSettings(seer: seer))
        }
    }
}

private struct SeerRequestSettings: ViewModifier {
    let seer: SeerService
    var editingID: UUID?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var options: SeerService.RequestOptions?
    @State private var loadedRevision: UUID?
    @State private var error: LocalizedStringResource?
    @State private var retry = UUID()

    func body(content: Content) -> some View {
        let state = seer.profileConnections
        let showAccount = editingID == nil && state.connections.count > 1
        let accountID = state.offersChoice ? nil : state.selected?.id
        // The selected account already has its controls on the main Seerr page.
        let targetID = editingID == accountID ? nil : editingID ?? accountID
        let connection = state.connections.first { $0.id == targetID && !$0.requiresRelink }
        let revision = seer.connectionRevision
        let loaded = loadedRevision == revision ? options : connection.flatMap { seer.preparedRequestOptions(for: $0.id) }
        let failed = loaded?.movies.failed == true || loaded?.tv.failed == true
        content.task(id: [revision, retry]) {
            error = nil
            guard let connection else { options = nil; loadedRevision = nil; return }
            do {
                let result = try await seer.requestOptions(for: connection.id)
                guard !Task.isCancelled, revision == seer.connectionRevision else { return }
                withAnimation(loaded == nil && !reduceMotion ? .smooth(duration: 0.25) : nil) {
                    loadedRevision = revision
                    options = result
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, revision == seer.connectionRevision else { return }
                options = nil
                self.error = "Couldn’t load request options."
            }
        }
        if showAccount || failed || error != nil || hasChoices(connection, loaded) {
            SettingsSectionGroup("Requests") {
                if showAccount {
                    let value = state.offersChoice ? Text("Ask each time") :
                        Text(verbatim: state.selected?.choiceLabel(in: state.connections, locale: locale) ?? "")
                    SettingsMenuRow(title: "Account", value: value,
                                    subtitle: state.offersChoice ? "Select an account above to set its request options." : nil) {
                        Picker("Account", selection: Binding(
                            get: { accountID },
                            set: { id in
                                guard id != accountID else { return }
                                do { try seer.setRequestAccount(id, expectedRevision: revision) }
                                catch { self.error = "Couldn’t save the Seerr preferences." }
                            }
                        )) {
                            Text("Ask each time").tag(Optional<UUID>.none)
                            ForEach(state.connections) { account in
                                Text(verbatim: account.choiceLabel(in: state.connections, locale: locale)).tag(Optional(account.id))
                            }
                        }
                    }
                }
                if let connection, let loaded {
                    rows(for: connection, isTV: false, options: loaded.movies, revision: revision)
                    rows(for: connection, isTV: true, options: loaded.tv, revision: revision)
                }
                if failed || error != nil {
                    Text(error ?? "Couldn’t load all request options.").foregroundStyle(.red)
                    Button("Try again") { retry = UUID() }.settingsActionRow()
                }
            }
        }
    }

    private func hasChoices(_ connection: SeerAccountConnection?, _ loaded: SeerService.RequestOptions?) -> Bool {
        guard let connection, let loaded else { return false }
        return [false, true].contains { isTV in
            let options = isTV ? loaded.tv : loaded.movies
            let defaults = seer.profileConnections.requestDefaults(for: connection, isTV: isTV)
            return options.showsServer(defaults) || options.showsQuality(defaults)
        }
    }

    @ViewBuilder private func rows(for connection: SeerAccountConnection, isTV: Bool,
                                   options: SeerRequestOptions, revision: UUID) -> some View {
        let defaults = seer.profileConnections.requestDefaults(for: connection, isTV: isTV)
        let qualityTitle: LocalizedStringResource = isTV ? "TV quality" : "Movie quality"
        if options.showsServer(defaults) {
            let serverTitle: LocalizedStringResource = isTV ? "TV server" : "Movie server"
            let tiersOnly = options.tiersOnly && !options.showsQuality(defaults)
            menu(tiersOnly ? qualityTitle : serverTitle, selection: defaults.server, options: options.servers) { server in
                guard server != defaults.server else { return }
                var updated = defaults
                updated.server = server
                if case .fixed = updated.quality { updated.quality = .seerr }
                save(updated, connection: connection, isTV: isTV, revision: revision)
            }
        }
        if options.showsQuality(defaults) {
            menu(qualityTitle, selection: defaults.quality, options: options.profiles) { quality in
                save(.init(server: defaults.server, quality: quality), connection: connection, isTV: isTV, revision: revision)
            }
        }
    }

    private func menu(_ title: LocalizedStringResource, selection: SeerRequestSelection,
                      options: [SeerRequestQuality], set: @escaping (SeerRequestSelection) -> Void) -> some View {
        let mixed = Set(options.map(\.is4k)).count > 1
        let value: Text
        switch selection {
        case .seerr: value = Text("Seerr default")
        case .ask: value = Text("Ask each time")
        case .fixed:
            value = options.first { $0.selection == selection }.map {
                Text(verbatim: $0.choiceLabel(mixed: mixed, locale: locale))
            } ?? Text("Unavailable")
        }
        return SettingsMenuRow(title: title, value: value) {
            Picker(selection: Binding(get: { selection }, set: set)) {
                Text("Seerr default").tag(SeerRequestSelection.seerr)
                Text("Ask each time").tag(SeerRequestSelection.ask)
                if case .fixed = selection, !options.contains(where: { $0.selection == selection }) {
                    Text("Unavailable").tag(selection).disabled(true)
                }
                ForEach(options) { option in
                    Text(verbatim: option.choiceLabel(mixed: mixed, locale: locale)).tag(option.selection)
                }
            } label: { Text(title) }
        }
    }

    private func save(_ defaults: SeerRequestDefaults, connection: SeerAccountConnection, isTV: Bool, revision: UUID) {
        let previous = seer.profileConnections.requestDefaults(for: connection, isTV: isTV)
        guard defaults != previous else { return }
        do {
            try seer.setRequestDefaults(defaults, connectionID: connection.id, isTV: isTV, expectedRevision: revision)
            if previous.server != defaults.server {
                if isTV { options?.tv.profiles = [] }
                else { options?.movies.profiles = [] }
            }
            loadedRevision = seer.connectionRevision
        } catch { self.error = "Couldn’t save the Seerr preferences." }
    }
}

private extension SeerRequestOptions {
    func showsServer(_ defaults: SeerRequestDefaults) -> Bool {
        if case .fixed = defaults.server { return true }
        return servers.count > 1 || (defaults.server == .ask && (failed || servers.isEmpty))
    }

    func showsQuality(_ defaults: SeerRequestDefaults) -> Bool {
        if case .fixed = defaults.quality { return true }
        return profiles.count > 1 || canAskForProfile || (defaults.quality == .ask && (failed || profiles.isEmpty && !tiersOnly))
    }
}

struct SeerConnectionDetail: View {
    let seer: SeerService
    let connectionID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var users: [SeerUser] = []
    @State private var error: LocalizedStringResource?
    @State private var reconnect = false

    var body: some View {
        SeerAccountPage {
            if let connection = seer.profileConnections.connections.first(where: { $0.id == connectionID }) {
                SettingsSectionGroup("Connection") {
                    SeerConnectionLabel(connection: connection)
                    if connection.requiresRelink {
                        Text("Choose the request account again.").foregroundStyle(.red)
                    }
                    if case .apiKey = connection.credential {
                        SettingsMenuRow(title: "Request as", value: Text(connection.accountName)) {
                            Picker("Request as", selection: Binding(
                                get: { connection.configuredUserID },
                                set: { value in
                                    do {
                                        if let value, !users.contains(where: { $0.id == value }) { throw AppError.notFound }
                                        try seer.setRequestUser(users.first { $0.id == value }, connectionID: connectionID)
                                    } catch { self.error = "Couldn’t change the request account." }
                                }
                            )) {
                                if !seer.refusesAdminRequests() { Text("Admin").tag(Optional<Int>.none) }
                                ForEach(users) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                        .disabled(users.isEmpty)
                    }
                    Button("Sign in again") { reconnect = true }.settingsActionRow()
                    Button("Remove connection", role: .destructive) {
                        do { try seer.removeConnection(connectionID); dismiss() }
                        catch { self.error = "Couldn’t remove the Seerr connection." }
                    }
                    .settingsActionRow()
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .modifier(SeerRequestSettings(seer: seer, editingID: connectionID))
            }
        }
        .sheet(isPresented: $reconnect) {
            SeerAccountEditor(seer: seer, replacing: connectionID)
        }
        .task(id: connectionID) {
            guard let connection = seer.profileConnections.connections.first(where: { $0.id == connectionID }),
                  case .apiKey = connection.credential else { return }
            do { users = try await seer.users(for: connectionID) }
            catch is CancellationError { return }
            catch { self.error = "Couldn’t load Seerr users." }
        }
    }
}

private extension SeerRequestQuality {
    func choiceLabel(mixed: Bool, locale: Locale) -> String {
        var parts = [serverName, profileName].compactMap { $0 }
        if parts.isEmpty || mixed {
            let tier = is4k ? "4K" : String(localized: LocalizedStringResource("Standard", locale: locale)) // l10n:content - Native option label rebuilt with the current locale and server-provided names.
            parts.insert(tier, at: 0)
        }
        return parts.joined(separator: " · ")
    }
}

private extension SeerAccountConnection {
    func choiceLabel(in connections: [SeerAccountConnection], locale: Locale) -> String { // l10n:content - Native menu boundary, recomputed with the current environment locale.
        let sameUser = connections.filter { $0.accountName == accountName && $0.baseURL == baseURL }
        var label = accountName
        if sameUser.count > 1 {
            switch credential {
            case .apiKey: label = String(localized: LocalizedStringResource("\(accountName) (API key)", locale: locale)) // l10n:content - Current-language menu title; the account name is content.
            case .session: label = String(localized: LocalizedStringResource("\(accountName) (Account)", locale: locale)) // l10n:content - Current-language menu title; the account name is content.
            }
        }
        if Set(connections.map(\.baseURL)).count > 1 {
            label += "\n\(name.isEmpty ? baseURL.absoluteString : name)"
        }
        return label
    }

    var configuredUserID: Int? {
        if case let .apiKey(_, id, _) = credential { return id }
        return nil
    }
}

private struct SeerAccountEditor: View {
    let seer: SeerService
    var replacing: UUID?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SeerAccountPage(dismissTitle: "Cancel") {
            SeerSignInForm(seer: seer, replacing: replacing, onConnected: { dismiss() })
        }
    }
}

private struct SeerConnectionLabel: View {
    let connection: SeerAccountConnection
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(connection.accountName)
            Text(connection.name.isEmpty ? connection.baseURL.absoluteString : connection.name)
                .font(.footnote).plozzForeground(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SeerAccountPage<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var title: Text = Text(verbatim: "Seerr")
    var dismissTitle: LocalizedStringResource = "Done"
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            SeerSettingsPage {
                VStack(alignment: .leading, spacing: 24) {
                    #if os(tvOS)
                    SettingsPageHeader(title)
                        .environment(\.settingsPageBackButton, AnyView(SettingsBackButton { dismiss() }))
                    #endif
                    content
                }
            }
            #if os(iOS)
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button { dismiss() } label: { Text(dismissTitle) } } }
            #else
            .onExitCommand { dismiss() }
            #endif
            .background { SettingsPageBackground() }
        }
    }
}

public extension View {
    func seerRequestDestination(_ seer: SeerService) -> some View {
        modifier(SeerDestinationHost(seer: seer))
    }
}

private struct SeerDestinationHost: ViewModifier {
    let seer: SeerService
    #if os(iOS)
    @State private var anchor = MediaRequestAnchor()
    #endif

    func body(content: Content) -> some View {
        content.background {
            SeerDestinationPresenter(seer: seer, pickerID: seer.requestPickerID, requestID: seer.pendingDestination)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        #if os(iOS)
        .environment(\.mediaRequestAnchor, anchor)
        #endif
    }
}

private struct SeerDestinationPresenter: UIViewControllerRepresentable {
    let seer: SeerService
    let pickerID: UUID?
    let requestID: UUID?

    func makeUIViewController(context: Context) -> SeerDestinationController {
        SeerDestinationController(seer: seer, locale: context.environment.locale)
    }

    func updateUIViewController(_ controller: SeerDestinationController, context: Context) {
        controller.locale = context.environment.locale
        #if os(iOS)
        controller.anchor = context.environment.mediaRequestAnchor
        #endif
        controller.update()
    }

    static func dismantleUIViewController(_ controller: SeerDestinationController, coordinator: ()) {
        controller.cancel()
    }
}

/// The request may originate inside a sheet; present from this scene's visible
/// controller instead of asking the already-covered root to open another modal.
private final class SeerDestinationController: UIViewController {
    let seer: SeerService
    var locale: Locale
    private var presentedRequestID: UUID?
    private weak var choice: UIViewController?
    #if os(iOS)
    var anchor: MediaRequestAnchor?
    #endif

    init(seer: SeerService, locale: Locale) {
        self.seer = seer
        self.locale = locale
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        update()
    }

    func update() {
        // Leave SwiftUI's update transaction before starting a UIKit transition.
        DispatchQueue.main.async { [weak self] in self?.synchronizeChoice() }
    }

    private func synchronizeChoice() {
        #if os(iOS)
        let presentationID = seer.requestPickerID
        if presentationID == presentedRequestID, let id = seer.pendingDestination,
           let host = choice as? UIHostingController<SeerChoicePopover> {
            if host.rootView.step.id != id {
                host.rootView = SeerChoicePopover(
                    seer: seer, pickerID: host.rootView.pickerID,
                    step: SeerChoiceStep(seer: seer, locale: locale, id: id)
                )
            }
            return
        }
        #else
        let presentationID = seer.pendingDestination
        #endif
        guard presentedRequestID != presentationID,
              var presenter = view.window?.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        if let transition = presenter.transitionCoordinator, transition.isAnimated {
            if transition.animate(alongsideTransition: nil, completion: { [weak self] _ in self?.update() }) {
                return
            }
        }
        // SwiftUI can coalesce dismissal of one choice and presentation of the next.
        if let choice, choice.presentingViewController != nil {
            guard !choice.isBeingDismissed else { return }
            choice.dismiss(animated: true) { [weak self] in self?.update() }
            return
        }
        presentedRequestID = nil
        guard let presentationID, let requestID = seer.pendingDestination else { return }
        let step = SeerChoiceStep(seer: seer, locale: locale, id: requestID)
        #if os(iOS)
        let alert = UIHostingController(rootView: SeerChoicePopover(
            seer: seer, pickerID: presentationID, step: step
        ))
        alert.overrideUserInterfaceStyle = presenter.traitCollection.userInterfaceStyle
        alert.modalPresentationStyle = .popover
        alert.sizingOptions = .preferredContentSize
        alert.view.backgroundColor = .clear
        if let popover = alert.popoverPresentationController {
            popover.delegate = self
            if let source = anchor?.view, source.window === view.window, source.isDescendant(of: presenter.view),
               !source.bounds.isEmpty, presenter.view.bounds.intersects(source.convert(source.bounds, to: presenter.view)) {
                popover.sourceView = source
                popover.sourceRect = .null
            } else {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        #else
        let compact = !seer.pendingQualities.isEmpty
        let heading = String(localized: step.heading) // l10n:content - UIKit requires the profile-language string.
        let alert = UIAlertController(title: compact ? nil : heading,
                                      message: compact ? heading : step.detail, preferredStyle: .alert)
        for (id, label) in step.options {
            alert.addAction(UIAlertAction(title: label, style: .default) { [weak self] _ in
                guard let self, seer.pendingDestination == requestID else { return }
                seer.chooseDestination(id)
            })
        }
        alert.addAction(UIAlertAction(title: step.cancel, style: .cancel) { [weak self] _ in
            guard let self, seer.pendingDestination == requestID else { return }
            seer.chooseDestination(nil)
        })
        #endif
        alert.view.tintColor = .label
        presentedRequestID = presentationID
        choice = alert
        presenter.present(alert, animated: true)
    }

    func cancel() {
        choice?.dismiss(animated: false)
        if let presentedRequestID, seer.requestPickerID == presentedRequestID || seer.pendingDestination == presentedRequestID {
            seer.chooseDestination(nil)
        }
    }
}

@MainActor
struct SeerChoiceStep: Identifiable {
    let id: UUID
    let heading: LocalizedStringResource
    let detail: String? // l10n:content - Server address or profile-language help resolved for UIKit presentation.
    let options: [(id: UUID, label: String)]
    let cancel: String

    init(seer: SeerService, locale: Locale, id: UUID) {
        self.id = id
        let qualities = seer.pendingQualities
        let prompt: LocalizedStringResource
        if let introduction = seer.pendingIntroduction {
            switch (introduction.isTV, introduction.scope) {
            case (false, .quality):
                prompt = LocalizedStringResource("How should movie quality be selected?", locale: locale)
            case (true, .quality):
                prompt = LocalizedStringResource("How should TV quality be selected?", locale: locale)
            case (false, .server):
                prompt = LocalizedStringResource("How should the movie server be selected?", locale: locale)
            case (true, .server):
                prompt = LocalizedStringResource("How should the TV server be selected?", locale: locale)
            case (false, .serverAndQuality):
                prompt = LocalizedStringResource("How should the server and quality be selected for movies?", locale: locale)
            case (true, .serverAndQuality):
                prompt = LocalizedStringResource("How should the server and quality be selected for TV?", locale: locale)
            case (_, .unavailable):
                prompt = LocalizedStringResource("Couldn’t load request options.", locale: locale)
            }
            let useDefault = (id: introduction.seerr, label: String(localized: LocalizedStringResource("Use Seerr default", locale: locale))) // l10n:content - UIKit action label in the profile language.
            if introduction.scope == .unavailable {
                detail = nil
                options = [useDefault]
            } else {
                detail = String(localized: LocalizedStringResource("Change this in Settings > Seerr.", locale: locale)) // l10n:content - Profile-language picker.
                options = [
                    (introduction.ask, String(localized: LocalizedStringResource("Ask every time", locale: locale))), // l10n:content - UIKit action label in the profile language.
                    useDefault,
                    (introduction.chooseDefault, String(localized: LocalizedStringResource("Choose a default", locale: locale))) // l10n:content - UIKit action label in the profile language.
                ]
            }
        } else if qualities.isEmpty {
            let connections = seer.profileConnections.connections
            let servers = Set(connections.map(\.baseURL))
            prompt = LocalizedStringResource("Request as", locale: locale)
            detail = servers.count == 1 ? servers.first?.absoluteString : nil
            let selected = seer.profileConnections.selected
            let ordered = (selected.map { [$0] } ?? []) + connections.filter { $0.id != selected?.id }
            options = ordered.map { ($0.id, $0.choiceLabel(in: connections, locale: locale)) }
        } else {
            if seer.choosingRequestDefault {
                prompt = qualities.contains { $0.serverName != nil }
                    ? LocalizedStringResource("Default server", locale: locale)
                    : LocalizedStringResource("Default quality", locale: locale)
            } else {
                prompt = qualities.contains { $0.serverName != nil }
                    ? LocalizedStringResource("Choose a server", locale: locale)
                    : LocalizedStringResource("Request quality", locale: locale)
            }
            detail = nil
            let mixed = Set(qualities.map(\.is4k)).count > 1
            options = qualities.map { ($0.id, $0.choiceLabel(mixed: mixed, locale: locale)) }
        }
        heading = prompt
        cancel = String(localized: LocalizedStringResource("Cancel", locale: locale)) // l10n:content - Shared native choice label.
    }
}

#if os(iOS)
extension SeerDestinationController: UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === choice,
              seer.requestPickerID == presentedRequestID else { return }
        seer.chooseDestination(nil)
    }
}

struct SeerChoicePopover: View {
    let seer: SeerService
    let pickerID: UUID
    let step: SeerChoiceStep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @State private var pageWidth: CGFloat = 0
    @State private var selected: UUID?
    @AccessibilityFocusState private var headingFocused: Bool

    var body: some View {
        // Measure the stable viewport: an incoming page can have zero width on its first layout.
        let distance = (pageWidth + 16) * (direction == .rightToLeft ? -1 : 1)
        ZStack {
            ViewThatFits(in: .vertical) {
                choices.fixedSize(horizontal: false, vertical: true)
                ScrollView { choices }
            }
            .geometryGroup()
            .id(step.id)
            .transition(reduceMotion ? .identity : .asymmetric(
                insertion: .offset(x: distance), removal: .offset(x: -distance)
            ))
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
        .clipped()
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: step.id)
        .padding(16)
        .frame(minWidth: 240, idealWidth: 300, maxWidth: 380, maxHeight: 480)
        .tint(Color.primary)
        .environment(\.locale, step.heading.locale)
        .onChange(of: step.id) { headingFocused = true }
        .accessibilityAction(.escape) { cancel() }
        .onKeyPress(.escape) { cancel(); return .handled }
    }

    private func cancel() {
        if seer.requestPickerID == pickerID { seer.chooseDestination(nil) }
    }

    private var choices: some View {
        VStack(spacing: 8) {
            Text(step.heading)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($headingFocused)
            if let detail = step.detail {
                Text(verbatim: detail).font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(step.options, id: \.id) { option in
                Button {
                    guard seer.requestPickerID == pickerID, seer.pendingDestination == step.id else { return }
                    selected = option.id
                    seer.chooseDestination(option.id)
                } label: {
                    Text(verbatim: option.label)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 22)
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .overlay(alignment: .trailing) {
                            if selected == option.id { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        }
                }
                .buttonStyle(.bordered)
                .accessibilityValue(Text("Loading"), isEnabled: selected == option.id)
                .allowsHitTesting(seer.pendingDestination == step.id)
                .accessibilityRespondsToUserInteraction(seer.pendingDestination == step.id)
            }
        }
        .multilineTextAlignment(.center)
    }
}
#endif

#endif
