#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if os(tvOS)
import CoreNetworking
import UIKit
#endif

// MARK: - Environment plumbing

private struct MediaItemActionHandlerKey: EnvironmentKey {
    static let defaultValue: (any MediaItemActionHandling)? = nil
}

private struct MediaItemActionContextKey: EnvironmentKey {
    static let defaultValue: MediaItemActionContext = .none
}

private struct MediaItemNavigatorKey: EnvironmentKey {
    static let defaultValue: MediaItemNavigator? = nil
}

private struct MediaPersonNavigatorKey: EnvironmentKey {
    static let defaultValue: ((MediaPerson) -> Void)? = nil
}

private struct MediaPersonSourceNavigatorKey: EnvironmentKey {
    static let defaultValue: ((MediaPerson, String?) -> Void)? = nil
}

public extension EnvironmentValues {
    @Entry package var removeFromUpcoming: (@MainActor (MediaItem) -> Void)?

    var mediaItemActionHandler: (any MediaItemActionHandling)? {
        get { self[MediaItemActionHandlerKey.self] }
        set { self[MediaItemActionHandlerKey.self] = newValue }
    }

    var mediaItemActionContext: MediaItemActionContext {
        get { self[MediaItemActionContextKey.self] }
        set { self[MediaItemActionContextKey.self] = newValue }
    }

    var mediaItemNavigator: MediaItemNavigator? {
        get { self[MediaItemNavigatorKey.self] }
        set { self[MediaItemNavigatorKey.self] = newValue }
    }

    var mediaPersonNavigator: ((MediaPerson) -> Void)? {
        get { self[MediaPersonNavigatorKey.self] }
        set { self[MediaPersonNavigatorKey.self] = newValue }
    }

    /// Person IDs are server-local and MediaPerson has no origin. Pass the account that
    /// supplied the credit.
    var mediaPersonSourceNavigator: ((MediaPerson, String?) -> Void)? {
        get { self[MediaPersonSourceNavigatorKey.self] }
        set { self[MediaPersonSourceNavigatorKey.self] = newValue }
    }
}

public extension View {
    func mediaItemActionHandler(_ handler: (any MediaItemActionHandling)?) -> some View {
        environment(\.mediaItemActionHandler, handler)
    }

    func mediaItemActionContext(_ context: MediaItemActionContext) -> some View {
        environment(\.mediaItemActionContext, context)
    }

    func mediaItemNavigator(
        _ navigate: ((MediaItem) -> Void)?,
        preservingInherited: Bool = false
    ) -> some View {
        modifier(MediaItemNavigatorScope(navigate: navigate, preservingInherited: preservingInherited))
    }

    func mediaPersonNavigator(_ navigate: ((MediaPerson) -> Void)?) -> some View {
        environment(\.mediaPersonNavigator, navigate)
    }

    func mediaPersonSourceNavigator(
        _ navigate: ((MediaPerson, String?) -> Void)?
    ) -> some View {
        environment(\.mediaPersonSourceNavigator, navigate)
    }

    /// Set nativeControl only when the content owns a NativeTVPoster button.
    func mediaItemContextMenu(
        for item: MediaItem, nativeControl: Bool = false,
        onNativePresentationChanged: ((Bool) -> Void)? = nil
    ) -> some View {
        modifier(MediaItemContextMenu(
            item: item, nativeControl: nativeControl, onNativePresentationChanged: onNativePresentationChanged
        ))
    }

    func mediaItemMenuNavigation(target: Binding<MediaItem?>) -> some View {
        modifier(MediaItemMenuNavigation(target: target))
    }
}

private struct MediaItemMenuNavigation: ViewModifier {
    @Binding var target: MediaItem?
    @Environment(\.mediaItemNavigator) private var navigator
    #if os(iOS)
    @Environment(\.mediaArtworkZoomSource) private var artworkSource
    @Environment(\.mediaItemArtworkNavigator) private var artworkNavigator
    #endif

    func body(content: Content) -> some View {
        content.task(id: target) {
            guard let destination = target else { return }
            do {
                try await Task.sleep(for: .milliseconds(450))
            } catch {
                return
            }
            guard !Task.isCancelled, target == destination else { return }
            target = nil
            #if os(iOS)
            switch destination.kind {
            case .movie, .series, .season, .episode:
                if let artworkSource, let artworkNavigator {
                    artworkNavigator(destination, artworkSource)
                    return
                }
            default:
                break
            }
            #endif
            navigator?(destination)
        }
    }
}

private struct MediaItemNavigatorScope: ViewModifier {
    let navigate: ((MediaItem) -> Void)?
    let preservingInherited: Bool
    @Environment(\.mediaItemNavigator) private var inheritedNavigator
    @State private var relay = MediaItemNavigationRelay()

    func body(content: Content) -> some View {
        content.environment(
            \.mediaItemNavigator,
            relay.update(navigate) ?? (preservingInherited ? inheritedNavigator : nil)
        )
    }
}

public struct MediaItemNavigator: Equatable {
    fileprivate let relay: MediaItemNavigationRelay

    @MainActor public init(_ navigate: @escaping (MediaItem) -> Void) {
        relay = MediaItemNavigationRelay()
        _ = relay.update(navigate)
    }

    fileprivate init(relay: MediaItemNavigationRelay) {
        self.relay = relay
    }

    @MainActor public func callAsFunction(_ item: MediaItem) {
        relay.perform(item)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.relay === rhs.relay }
}

@MainActor
fileprivate final class MediaItemNavigationRelay {
    private var navigate: ((MediaItem) -> Void)?

    func perform(_ item: MediaItem) {
        navigate?(item)
    }

    func update(_ navigate: ((MediaItem) -> Void)?) -> MediaItemNavigator? {
        self.navigate = navigate
        return navigate == nil ? nil : MediaItemNavigator(relay: self)
    }
}

// MARK: - The menu

public struct SeasonWatchStateMenu<MenuLabel: View>: View {
    private let season: MediaItem
    private let context: MediaItemActionContext
    private let action: () -> Void
    private let label: MenuLabel
    @Environment(\.mediaItemActionHandler) private var handler

    public init(
        for season: MediaItem,
        liveEpisodes: [MediaItem] = [],
        action: @escaping () -> Void,
        @ViewBuilder label: () -> MenuLabel
    ) {
        self.season = season
        var context = MediaItemActionContext.none
        context.seasonEpisodes = liveEpisodes
        self.context = context
        self.action = action
        self.label = label()
    }

    public var body: some View {
        let handler = handler
        let actions = MediaItemActionCatalog.seasonWatchActions(
            for: season,
            availableActions: { handler?.actions(for: $0, context: context) ?? [] }
        )
        if actions.isEmpty {
            Button(action: action) { label }
        } else {
            Menu {
                ForEach(actions) { menuAction in
                    Button {
                        handler?.perform(menuAction, on: season, context: context)
                    } label: {
                        if menuAction == .markWatched {
                            Label("Mark Season Watched", systemImage: menuAction.systemImage)
                        } else {
                            Label("Mark Season Unwatched", systemImage: menuAction.systemImage)
                        }
                    }
                }
            } label: {
                label
            } primaryAction: {
                action()
            }
            #if os(tvOS)
            .menuStyle(.button)
            #endif
        }
    }
}

public struct MediaItemContextMenu: ViewModifier {
    private let item: MediaItem
    private let nativeControl: Bool
    private let onNativePresentationChanged: ((Bool) -> Void)?
    @Environment(\.mediaItemActionHandler) private var handler
    @Environment(\.mediaItemActionContext) private var context
    @Environment(\.removeFromUpcoming) private var removeFromUpcoming
    @Environment(\.mediaItemNavigator) private var navigator
    #if os(tvOS)
    @Environment(\.plozzStagedPosterShelf) private var stagedShelf
    #endif
    /// tvOS retains the lifted card snapshot for about 300 ms during menu dismissal. Pushing
    /// sooner can strand the poster over the destination.
    @State private var pendingNavigationTarget: MediaItem?

    public init(
        item: MediaItem, nativeControl: Bool = false,
        onNativePresentationChanged: ((Bool) -> Void)? = nil
    ) {
        self.item = item
        self.nativeControl = nativeControl
        self.onNativePresentationChanged = onNativePresentationChanged
    }

    public func body(content: Content) -> some View {
        #if os(tvOS)
        if stagedShelf != nil, !nativeControl, handler != nil {
            content.contextMenu {
                ShowcaseMenuContent { menuItems(availableActions()) }
            }
            .mediaItemMenuNavigation(target: $pendingNavigationTarget)
        } else {
            resolvedMenu(content: content)
        }
        #else
        resolvedMenu(content: content)
        #endif
    }

    @ViewBuilder
    private func resolvedMenu(content: Content) -> some View {
        let actions = availableActions()
        if !actions.isEmpty || removeFromUpcoming != nil {
            #if os(tvOS)
            if nativeControl {
                content
                    .environment(\.nativeMediaItemMenu, NativeMediaItemMenu(
                        item: item, actions: actions, context: context,
                        handlerIdentity: handler.map(ObjectIdentifier.init),
                        navigator: navigator, perform: perform,
                        onPresentationChanged: onNativePresentationChanged
                    ))
                    .mediaItemMenuNavigation(target: $pendingNavigationTarget)
            } else {
                swiftUIMenu(content: content, actions: actions)
            }
            #else
            swiftUIMenu(content: content, actions: actions)
            #endif
        } else {
            content
        }
    }

    private func swiftUIMenu(content: Content, actions: [MediaItemAction]) -> some View {
        content.contextMenu { menuItems(actions) }
            .mediaItemMenuNavigation(target: $pendingNavigationTarget)
    }

    @ViewBuilder
    private func menuItems(_ actions: [MediaItemAction]) -> some View {
        let setApart = actions.filter(\.isSetApartInMenu)
        let main = actions.filter { !$0.isSetApartInMenu }
        menuButtons(for: main)
        #if os(iOS)
        if let url = item.metadataProvenance.wetrakrWatchlistURL {
            WetrakrWatchlistLink(url: url)
        }
        #endif
        if !setApart.isEmpty || removeFromUpcoming != nil {
            Section {
                if let removeFromUpcoming {
                    RemoveFromUpcomingButton { removeFromUpcoming(item) }
                }
                menuButtons(for: setApart)
            }
        }
    }

    @ViewBuilder
    private func menuButtons(for actions: [MediaItemAction]) -> some View {
        ForEach(actions) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                perform(action)
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .accessibilityLabel(Text(action.title))
            .accessibilityValue(
                action.accessibilityState.map(Text.init) ?? Text(verbatim: "")
            )
        }
    }

    private func availableActions() -> [MediaItemAction] {
        let actions = handler?.actions(for: item, context: context) ?? []
        return actions.filter { !$0.isNavigation || navigator != nil }
    }

    private func perform(_ action: MediaItemAction) {
        if action.isNavigation {
            navigate(action)
        } else {
            handler?.perform(action, on: item, context: context)
        }
    }

    private func navigate(_ action: MediaItemAction) {
        pendingNavigationTarget = item.navigationTarget(for: action)
    }
}

#if os(tvOS)
private struct ShowcaseMenuContent<Items: View>: View {
    let items: () -> Items
    var body: some View { items() }
}

struct NativeMediaItemMenu {
    let item: MediaItem
    let actions: [MediaItemAction]
    var context: MediaItemActionContext = .none
    var handlerIdentity: ObjectIdentifier?
    var navigator: MediaItemNavigator?
    let perform: (MediaItemAction) -> Void
    var onPresentationChanged: ((Bool) -> Void)? = nil
}

private struct NativeMediaItemMenuKey: EnvironmentKey {
    static var defaultValue: NativeMediaItemMenu? { nil }
}

extension EnvironmentValues {
    var nativeMediaItemMenu: NativeMediaItemMenu? {
        get { self[NativeMediaItemMenuKey.self] }
        set { self[NativeMediaItemMenuKey.self] = newValue }
    }
}

@MainActor
final class NativeMediaItemMenuCoordinator: NSObject, UIContextMenuInteractionDelegate {
    private var configuration: NativeMediaItemMenu?
    private var locale: Locale?
    private var generation = 0
    private weak var button: UIButton?
    private(set) var menu: UIMenu?
    private(set) var interaction: UIContextMenuInteraction?
    private var isPresented = false
    private var presentationRevision = 0
    var onPresentationChanged: ((Bool) -> Void)?

    func dismantle() {
        generation += 1
        presentationRevision += 1
        // SwiftUI is tearing down the owning graph. Prevent callbacks from mutating its
        // State.
        configuration = nil
        onPresentationChanged = nil
        button = nil
        locale = nil
        menu = nil
        isPresented = false
        let interaction = self.interaction
        self.interaction = nil
        interaction?.dismissMenu()
        if let interaction { interaction.view?.removeInteraction(interaction) }
    }

    func update(_ configuration: NativeMediaItemMenu?, locale: Locale, button: UIButton, interactionView: UIView) {
        let siblingsMatch = (self.configuration?.context.orderedSiblings ?? []).elementsEqual(
            configuration?.context.orderedSiblings ?? []
        ) { $0.id == $1.id && $0.sourceAccountID == $1.sourceAccountID }
        let scopeChanged = self.button !== button
            || (interaction != nil && interaction?.view !== interactionView)
            || self.configuration?.item.id != configuration?.item.id
            || self.configuration?.item.sourceAccountID != configuration?.item.sourceAccountID
            || !siblingsMatch
            || self.configuration?.context.precedingContainerIDs != configuration?.context.precedingContainerIDs
            || self.configuration?.handlerIdentity != configuration?.handlerIdentity
            || self.configuration?.navigator != configuration?.navigator
        let changed = scopeChanged || self.configuration?.actions != configuration?.actions || self.locale != locale
        if scopeChanged {
            presentationRevision += 1
            notifyPresentationChanged(false)
        }
        if let interaction, self.button !== button || interaction.view !== interactionView {
            interaction.dismissMenu()
            interaction.view?.removeInteraction(interaction)
            self.interaction = nil
            isPresented = false
        }
        self.button = button
        self.configuration = configuration
        self.locale = locale
        guard changed else { return }
        generation += 1
        guard let configuration else {
            interaction?.dismissMenu()
            if let interaction { interaction.view?.removeInteraction(interaction) }
            interaction = nil
            menu = nil
            isPresented = false
            return
        }
        if interaction == nil {
            let interaction = UIContextMenuInteraction(delegate: self)
            interactionView.addInteraction(interaction)
            self.interaction = interaction
        }
        let generation = generation
        func makeAction(_ action: MediaItemAction) -> UIAction {
            UIAction(
                title: NativePosterText.localized(action.title).resolve(locale: locale),
                image: UIImage(systemName: action.systemImage),
                attributes: action.isDestructive ? .destructive : []
            ) { [weak self] _ in
                guard let self else { return }
                guard self.generation == generation else {
                    PlozzLog.app.debug("Ignoring an obsolete media menu action after its context changed")
                    return
                }
                self.configuration?.perform(action)
            }
        }
        var children: [UIMenuElement] = configuration.actions.filter { !$0.isSetApartInMenu }.map(makeAction)
        let separated = configuration.actions.filter(\.isSetApartInMenu)
        if !separated.isEmpty {
            children.append(UIMenu(options: .displayInline, children: separated.map(makeAction)))
        }
        let menu = UIMenu(children: children)
        self.menu = menu
        if isPresented {
            if scopeChanged {
                interaction?.dismissMenu()
            } else {
                interaction?.updateVisibleMenu { _ in menu }
            }
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu, let button, button.isEnabled, button.window != nil else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        highlightPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        cardPreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemWithIdentifier identifier: any NSCopying
    ) -> UITargetedPreview? {
        cardPreview()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        isPresented = true
        presentationRevision += 1
        notifyPresentationChanged(true)
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
        animator: (any UIContextMenuInteractionAnimating)?
    ) {
        isPresented = false
        let revision = presentationRevision
        let complete: @MainActor () -> Void = { [weak self] in
            guard let self, self.presentationRevision == revision else { return }
            self.notifyPresentationChanged(false)
        }
        if let animator {
            animator.addCompletion(complete)
        } else {
            complete()
        }
    }

    private func notifyPresentationChanged(_ presented: Bool) {
        onPresentationChanged?(presented)
        configuration?.onPresentationChanged?(presented)
    }

    private func cardPreview() -> UITargetedPreview? {
        guard let view = interaction?.view, view.window != nil else { return nil }
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        return UITargetedPreview(view: view, parameters: parameters)
    }
}
#endif

extension MediaItem {
    public func navigationTarget(for action: MediaItemAction) -> MediaItem? {
        switch action {
        case .goToSeason:
            return seasonNavigationTarget
        case .goToMovie, .goToEpisode:
            return self
        case .browseFiles:
            guard let fileBrowserContainerID, !fileBrowserContainerID.isEmpty else { return nil }
            return MediaItem(
                id: fileBrowserContainerID,
                title: title,
                kind: .folder,
                allowsTitleBasedMetadataMatching: false,
                sourceAccountID: sourceAccountID
            )
        case .markWatched, .markUnwatched, .markWatchedUpToHere,
             .addToWatchlist, .removeFromWatchlist, .refreshMetadata,
             .startDownload, .pauseDownload, .resumeDownload, .removeDownload,
             .removeFromContinueWatching, .dropShow, .undropShow:
            return nil
        }
    }

    /// Season navigation prefers series detail with the episode's season preselected. Use
    /// standalone season detail only when the series ID is missing.
    var seasonNavigationTarget: MediaItem? {
        if let seriesID {
            return MediaItem(
                id: seriesID,
                title: parentTitle ?? "Series",
                kind: .series,
                seasonID: seasonID,
                sourceAccountID: sourceAccountID
            )
        }
        guard let seasonID else { return nil }
        let title = seasonNumber.map { "Season \($0)" } ?? "Season"
        return MediaItem(
            id: seasonID,
            title: title,
            kind: .season,
            parentTitle: parentTitle,
            seasonNumber: seasonNumber,
            sourceAccountID: sourceAccountID
        )
    }
}

#endif
