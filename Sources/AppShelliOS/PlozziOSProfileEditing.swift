#if os(iOS)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var hasVisibleSettingsNavigationEntry = false

    var plozziOSUsesVerticalToolbar: Bool {
        // SDK 27.1 introduced the native rail APIs; older SDKs keep their layout.
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            return toolbarVerticalEdge != nil
        }
        #endif
        return false
    }
}

struct PlozziOSSettingsToolbarItem<LeadingActions: View>: ToolbarContent {
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    let horizontalPlacement: ToolbarItemPlacement
    let leadingActions: LeadingActions
    let onEditHome: (() -> Void)?
    let onEditLibrary: (() -> Void)?
    let action: () -> Void

    init(
        horizontalPlacement: ToolbarItemPlacement = .topBarTrailing,
        @ViewBuilder leadingActions: () -> LeadingActions = { EmptyView() },
        onEditHome: (() -> Void)? = nil,
        onEditLibrary: (() -> Void)? = nil,
        action: @escaping () -> Void
    ) {
        self.horizontalPlacement = horizontalPlacement
        self.leadingActions = leadingActions()
        self.onEditHome = onEditHome
        self.onEditLibrary = onEditLibrary
        self.action = action
    }

    var body: some ToolbarContent {
        item.plozziOSPageActions()
    }

    @ToolbarContentBuilder
    private var item: some ToolbarContent {
        if #available(iOS 26.0, *) {
            profileItem.sharedBackgroundVisibility(.hidden)
        } else {
            profileItem
        }
    }

    private var profileItem: some ToolbarContent {
        ToolbarItem(placement: placement) {
            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                leadingActions
                PlozziOSSettingsAvatarButton(
                    diameter: usesVerticalToolbar ? 48 : PlozziOSPageHeaderLayout.actionDiameter,
                    onEditHome: onEditHome,
                    onEditLibrary: onEditLibrary,
                    action: action
                )
            }
            .fixedSize()
        }
    }

    private var placement: ToolbarItemPlacement {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *), usesVerticalToolbar {
            return .topBarPinnedTrailing
        }
        #endif
        return horizontalPlacement
    }
}

/// The settings entry point shown across the iOS app — Home, Search, Downloads
/// and the empty-library shell. It renders the **active profile's real avatar**
/// (borrowed photo, emoji, or symbol on its chosen colour, via the shared
/// `ProfileAvatarView`) instead of a generic gear, so the control both opens
/// Settings and shows "who's watching." Reads the active profile from the
/// environment app model so any toolbar can drop it in with just an action.
struct PlozziOSSettingsAvatarButton: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.themePalette) private var palette
    var diameter: CGFloat = PlozziOSPageHeaderLayout.actionDiameter
    var onEditHome: (() -> Void)?
    var onEditLibrary: (() -> Void)?
    let action: () -> Void

    private func menu(for avatar: ProfileAvatarView) -> ProfileMenu? {
        if let onEditHome { return ProfileMenu(avatar: avatar, page: .home, edit: onEditHome, settings: action) }
        if let onEditLibrary { return ProfileMenu(avatar: avatar, page: .library, edit: onEditLibrary, settings: action) }
        return nil
    }

    var body: some View {
        let profile = appModel.profiles.activeProfile
        let avatar = ProfileAvatarView(
            profile: profile, size: diameter - 2 * PlozziOSPageHeaderLayout.profileInset,
            rendersAsImage: true
        )
        Group {
            if let menu = menu(for: avatar) {
                menu
                    .frame(width: diameter, height: diameter)
                    .accessibilityIdentifier("\(menu.page.rawValue)-profile-menu")
                    .tint(palette.primaryText)
            } else {
                Button(action: action) {
                    Label { Text("Settings for \(profile.name)") } icon: { avatar }
                }
                .plozziOSPageAction(diameter: diameter)
            }
        }
        .accessibilityLabel(Text("Settings for \(profile.name)"))
    }
}

private struct ProfileMenu: UIViewRepresentable {
    enum Page: String {
        case home, library

        var editTitle: LocalizedStringResource {
            switch self {
            case .home: "Edit Home"
            case .library: "Edit library"
            }
        }
    }

    let avatar: ProfileAvatarView
    let page: Page
    let edit: () -> Void
    let settings: () -> Void

    func makeUIView(context: Context) -> Control {
        let control = Control(type: .system)
        control.showsMenuAsPrimaryAction = true
        return control
    }

    func updateUIView(_ control: Control, context: Context) {
        let reduced = context.environment.plozzReduceTransparency
        if control.reducedTransparency != reduced {
            control.reducedTransparency = reduced
            var configuration: UIButton.Configuration
            if #available(iOS 26.0, *), !reduced {
                configuration = .glass()
            } else {
                configuration = .gray()
            }
            configuration.cornerStyle = .capsule
            configuration.contentInsets = .zero
            configuration.image = control.configuration?.image
            control.configuration = configuration
        }
        let scale = context.environment.displayScale
        if control.actions?.avatar.profile != avatar.profile || control.actions?.avatar.size != avatar.size
            || control.imageScale != scale {
            control.imageTask?.cancel()
            control.imageScale = scale
            control.configuration?.image = avatar.cachedMenuImage(scale: scale)
            if control.configuration?.image == nil {
                control.imageTask = Task { @MainActor [weak control, avatar] in
                    let image = await avatar.loadMenuPhoto(scale: scale)
                    guard !Task.isCancelled else { return }
                    control?.configuration?.image = image
                }
            }
        }
        let previousPage = control.actions?.page
        control.actions = self
        let locale = context.environment.locale
        guard previousPage != page || control.locale != locale else { return }
        control.locale = locale
        func localized(_ resource: LocalizedStringResource) -> String {
            var resource = resource
            resource.locale = locale
            return String(localized: resource) // l10n:content - UIKit menu titles rebuild when the environment locale changes.
        }
        // UIKit can place Edit directly over the avatar. A retry should leave the menu open.
        let edit = UIAction(
            title: localized(page.editTitle), image: UIImage(systemName: "pencil"), attributes: .keepsMenuPresented
        ) { [weak control] _ in
            guard let control, !control.consumeAvatarRetry() else { return }
            control.contextMenuInteraction?.dismissMenu()
            control.actions?.edit()
        }
        edit.accessibilityIdentifier = "\(page.rawValue)-profile-edit"
        let settings = UIAction(title: localized("Settings"),
                                image: UIImage(systemName: "gearshape")) { [weak control] _ in
            control?.actions?.settings()
        }
        settings.accessibilityIdentifier = "\(page.rawValue)-profile-settings"
        control.menu = UIMenu(children: [edit, settings])
    }

    static func dismantleUIView(_ control: Control, coordinator: ()) {
        control.imageTask?.cancel()
        control.actions = nil
        control.stopObserving()
        control.contextMenuInteraction?.dismissMenu()
    }

    final class Control: UIButton, UIGestureRecognizerDelegate {
        var imageTask: Task<Void, Never>?
        var imageScale: CGFloat?
        var reducedTransparency: Bool?
        var locale: Locale?
        var actions: ProfileMenu?
        private var isAvatarRetry = false

        private lazy var retryObserver: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer()
            tap.delegate = self
            return tap
        }()

        // The menu receives the second touch, not the button. Observe UIKit's
        // tap sequence without claiming touches or delaying other selections.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            isAvatarRetry = touch.tapCount > 1 && bounds.contains(touch.location(in: self))
            return false
        }

        func consumeAvatarRetry() -> Bool {
            defer { isAvatarRetry = false }
            return isAvatarRetry
        }

        func stopObserving() {
            retryObserver.view?.removeGestureRecognizer(retryObserver)
            isAvatarRetry = false
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
            window?.addGestureRecognizer(retryObserver)
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
            animator: (any UIContextMenuInteractionAnimating)?
        ) {
            stopObserving()
            super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        }
    }
}

/// Thin host wrapping the shared `ProfileEditorView` for iOS create / edit /
/// delete. All persistence flows through the single draft-based
/// `PlozziOSAppModel.saveProfile(_:)` / `removeProfile(_:)` path — the same
/// model and fields tvOS uses — so there's one source of truth for profile
/// policy. Only the active viewer's editor can borrow its connected account photos.
struct PlozziOSProfileEditorHost: View {
    let appModel: PlozziOSAppModel
    let editingProfile: Profile?
    let canDelete: Bool
    let onFinished: () -> Void
    /// Whether a newly created profile should be a Kids Profile.
    var createsKidsProfile: Bool = false
    let onCreate: ((ProfileDraft) -> Void)?

    init(
        appModel: PlozziOSAppModel,
        editingProfile: Profile? = nil,
        canDelete: Bool = false,
        createsKidsProfile: Bool = false,
        onCreate: ((ProfileDraft) -> Void)? = nil,
        onFinished: @escaping () -> Void
    ) {
        self.appModel = appModel
        self.editingProfile = editingProfile
        self.canDelete = canDelete
        self.createsKidsProfile = createsKidsProfile
        self.onCreate = onCreate
        self.onFinished = onFinished
    }

    var body: some View {
        ProfileEditorView(
            editingProfile: editingProfile,
            canDelete: canDelete,
            photoSourceAccounts: editingProfile?.id == appModel.profiles.activeProfileID
                ? appModel.accountsProviders.navigationAccounts : [],
            existingColorIndices: appModel.profiles.profiles.map(\.colorIndex),
            existingEmojiAvatars: appModel.profiles.profiles.compactMap(\.avatarEmoji),
            plexHomeUsersFetcher: { accountID in
                await appModel.plexHomeUsers.plexHomeUsers(forAccountID: accountID)
            },
            isSetupStep: editingProfile == nil,
            onSave: { draft in
                if draft.id == nil, let onCreate {
                    onCreate(draft)
                } else {
                    appModel.saveProfile(draft, isKids: createsKidsProfile)
                }
                onFinished()
            },
            onDelete: deleteHandler,
            onCancel: onFinished
        )
    }

    private var deleteHandler: (() -> Void)? {
        guard canDelete, let id = editingProfile?.id else { return nil }
        return {
            appModel.removeProfile(id)
            onFinished()
        }
    }
}

/// The profile's own name, avatar and colour as a PUSHED page that can dismiss
/// itself.
///
/// `PlozziOSProfileEditorHost` reports completion through `onFinished`, which a
/// navigation destination has no way to satisfy: the compact layout passed an
/// empty closure, so Save persisted but never popped and Cancel did nothing at
/// all. Owning `dismiss` here is what makes it work as a pushed page.
struct PlozziOSProfileAppearancePage: View {
    let appModel: PlozziOSAppModel
    let profileID: String

    @Environment(\.dismiss) private var dismiss

    private var profile: Profile? {
        appModel.profiles.profiles.first(where: { $0.id == profileID })
    }

    var body: some View {
        if let profile {
            PlozziOSProfileEditorHost(
                appModel: appModel,
                editingProfile: profile,
                // Deleting is a parental control; this page is not.
                canDelete: false,
                onFinished: { dismiss() }
            )
        }
    }
}
#endif
