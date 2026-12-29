#if os(tvOS)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

/// tvOS profile picker — the "Who's watching?" screen.
///
/// Selection-only. Tapping a tile activates that profile; there is no Edit
/// mode and no per-tile account toggles. Profile editing lives in Settings →
/// Profile after selection. An "Add Profile" tile is shown only when the
/// caller passes a non-nil `onAddProfile` (i.e. from Settings → "Manage
/// Profiles"); the launch picker hides it.
public struct ProfilePickerView: View {
    public static var avatarSize: CGFloat { ProfilePickerLayout.avatarSize }
    public static var nameFont: Font { ProfilePickerLayout.nameFont }
    private let profiles: [Profile]
    private let activeProfileID: String?
    private let title: LocalizedStringResource
    private let onSelect: (Profile) -> Void
    private let onAddProfile: (() -> Void)?
    /// Opens the focused profile's settings. When non-nil an Edit affordance
    /// appears under whichever tile has focus.
    private let onEditProfile: ((Profile) -> Void)?
    /// Creates a restricted profile directly. A separate entry point rather than
    /// a toggle buried in the editor, the way YouTube splits "Add account" from
    /// "Add a kid account": the decision is clearest at the moment of creation,
    /// and it means the restriction is on from the profile's first second rather
    /// than after a trip through Settings.
    private let onAddKidsProfile: (() -> Void)?
    private let onCancel: (() -> Void)?
    private let onOpenSettings: (() -> Void)?
    private let showsPINLock: (Profile) -> Bool
    private let identityNamespace: Namespace.ID?
    private let isCovered: Bool
    private let isClearingForHandoff: Bool
    private let isIdentitySource: Bool
    private var isTransitioning: Bool { isCovered || isClearingForHandoff || !isEnabled }
    @Namespace private var fallbackIdentity
    @State private var selectedForReturnID: String?

    @Environment(\.themePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        profiles: [Profile],
        activeProfileID: String?,
        title: LocalizedStringResource = "Who's watching?",
        onSelect: @escaping (Profile) -> Void,
        onAddProfile: (() -> Void)? = nil,
        onEditProfile: ((Profile) -> Void)? = nil,
        onAddKidsProfile: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        showsPINLock: @escaping (Profile) -> Bool = { $0.showsPINLock },
        identityNamespace: Namespace.ID? = nil,
        isCovered: Bool = false,
        isClearingForHandoff: Bool = false,
        isIdentitySource: Bool = true
    ) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID
        self.title = title
        self.onSelect = onSelect
        self.onAddProfile = onAddProfile
        self.onEditProfile = onEditProfile
        self.onAddKidsProfile = onAddKidsProfile
        self.onCancel = onCancel
        self.onOpenSettings = onOpenSettings
        self.showsPINLock = showsPINLock
        self.identityNamespace = identityNamespace
        self.isCovered = isCovered
        self.isClearingForHandoff = isClearingForHandoff
        self.isIdentitySource = isIdentitySource
    }


    /// What currently holds focus. Richer than a profile id because each column
    /// now has two focusable controls — the tile and its own Edit button — and
    /// the column needs to stay "open" while either of them is focused.
    @FocusState private var focus: PickerFocus?
    @State private var hasFocusedProfile = false

    /// The profile the focus is currently within, whichever of its two controls
    /// holds it. Drives the background wash. `nil` while focus is on an Add tile
    /// or before focus settles.
    private var focusedProfileID: String? {
        switch focus {
        case let .profile(id), let .edit(id): return id
        default: return nil
        }
    }
    /// The profile the background has actually *committed* to. Updated only after
    /// focus rests on a tile for `backgroundSettleDelay`, so sweeping across tiles
    /// (1 → 2 → 3) skips the in-between profiles entirely — the wash only fades to
    /// where you land and pause, never to the ones you pass through.
    @State private var settledProfileID: String?
    /// Per-profile resolved colors (instant base + progressive photo extraction).
    @State private var palettes = ProfileBackgroundPalettes()

    /// How long focus must rest on a tile before the background fades to it.
    private let backgroundSettleDelay: Duration = .milliseconds(300)
    /// The profile whose colors the background should currently show. Before
    /// focus settles (i.e. at startup) it is pinned to the **default-focused**
    /// profile — the last-active one if there is one, else the first tile — which
    /// is exactly the tile tvOS opens focus on. Because the opening focus and the
    /// opening wash agree, the background never flashes a different profile's
    /// color before settling. Once focus rests on a tile, that tile drives it.
    private var backgroundProfile: Profile? {
        let id = settledProfileID ?? defaultFocusID
        return profiles.first { $0.id == id } ?? profiles.first
    }

    /// The tile that should hold focus when the picker first appears: the
    /// last-active profile (so resuming is a single click), falling back to the
    /// first profile on a first-ever launch with no active profile.
    private var defaultFocusID: String? {
        profiles.first { $0.id == selectedForReturnID }?.id
            ?? profiles.first { $0.id == activeProfileID }?.id ?? profiles.first?.id
    }

    private var awaitingInitialProfileFocus: Bool {
        !profiles.isEmpty && !hasFocusedProfile
    }

    /// Resolve the *settled* (else default) tile's center into unit coordinates
    /// of the background, so the colored glow pools around the icon the wash has
    /// committed to. Deliberately driven by `settledProfileID`, **not** the live
    /// `focusedProfileID`: if the glow chased raw focus it would animate its
    /// full-screen mask center on every focus move, stacking overlapping 0.6s
    /// transitions and re-rendering the whole background as you sweep across
    /// tiles — the source of the rapid-focus lag. Tracking the settled profile
    /// instead means a fast sweep does zero background work; the glow only eases
    /// to where you land and pause, which is the intended "settle-then-fade"
    /// behaviour. Falls back to centre before any tile is measured.
    private func focalPoint(centers: [String: Anchor<CGPoint>], proxy: GeometryProxy) -> UnitPoint {
        let id = settledProfileID ?? defaultFocusID
        guard let id, let anchor = centers[id] else { return .center }
        let point = proxy[anchor]
        let size = proxy.size
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: point.x / size.width, y: point.y / size.height)
    }


    /// Each column's own Edit button, directly beneath its avatar.
    ///
    /// Rendered for every profile rather than as one shared slot, so it reads as
    /// belonging to the profile it sits under. It's always present in the layout
    /// — a button that only *existed* while focused could never receive the Down
    /// press meant to reach it — but it only becomes visible when focus is
    /// somewhere in that column, so the row stays quiet while you scan across it.
    @ViewBuilder
    private func editButton(for profile: Profile, onEdit: @escaping (Profile) -> Void) -> some View {
        let isRevealed = focusedProfileID == profile.id
        Button {
            onEdit(profile)
        } label: {
            Text("Edit")
                .font(.callout.weight(.semibold))
        }
        .buttonStyle(.bordered)
        .focused($focus, equals: .edit(profile.id))
        .opacity(isRevealed ? 1 : 0)
        // Unreachable when hidden, so the focus engine can't land on an
        // invisible control coming from an odd angle.
        .disabled(!isRevealed)
        .animation(.easeOut(duration: 0.15), value: isRevealed)
    }

    public var body: some View {
        VStack(spacing: 48) {
            Text(title)
                .font(.system(size: 56, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))

            // One horizontal run rather than a wrapping grid. Profiles are a
            // short list you scan left-to-right, and a single row keeps the
            // Edit affordance directly under whatever has focus — with a grid
            // it would have to sit under a *row*, which reads as belonging to
            // all of them.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: ProfilePickerLayout.tileSpacing) {
                    ForEach(profiles) { profile in
                        VStack(spacing: 20) {
                            ProfileTile(
                                profile: profile, showsLock: showsPINLock(profile),
                                isSelected: isTransitioning && profile.id == selectedForReturnID,
                                identity: PINProfileTransition(
                                    profileID: reduceMotion ? "static-picker-\(profile.id)" : profile.id,
                                    namespace: identityNamespace ?? fallbackIdentity,
                                    isSource: reduceMotion || isIdentitySource || profile.id != selectedForReturnID
                                )
                            ) {
                                selectedForReturnID = profile.id
                                onSelect(profile)
                            }
                            .focused($focus, equals: .profile(profile.id))
                            .disabled(awaitingInitialProfileFocus && profile.id != defaultFocusID)
                            .anchorPreference(key: TileCentersKey.self, value: .center) {
                                [profile.id: $0]
                            }
                            .animation(nil) { content in
                                content.opacity(isCovered && profile.id == selectedForReturnID ? 0 : 1)
                            }
                            .modifier(ProfilePickerDeparture(
                                isDeparting: isClearingForHandoff && profile.id != selectedForReturnID
                            ))

                            if let onEditProfile {
                                editButton(for: profile, onEdit: onEditProfile)
                                    .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))
                            }
                        }
                        // Keep each profile's tile and its Edit button in one
                        // focus region, so Down reaches that column's button
                        // rather than the nearest one in another column.
                        .focusSection()
                    }
                    if let onAddProfile {
                        AddProfileTile(
                            title: "Add Profile",
                            systemImage: "plus",
                            isProminent: true,
                            action: onAddProfile
                        )
                        .focused($focus, equals: .add)
                        .disabled(awaitingInitialProfileFocus)
                        .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))
                    }
                    if let onAddKidsProfile {
                        AddProfileTile(
                            title: KidsProfileCopy.addTile,
                            systemImage: "figure.and.child.holdinghands",
                            isProminent: false,
                            action: onAddKidsProfile
                        )
                        .focused($focus, equals: .addKids)
                        .disabled(awaitingInitialProfileFocus)
                        .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))
                    }
                }
                .padding(.horizontal, ProfilePickerLayout.rowPadding)
                // Room for the focus halo + lift, which would otherwise be
                // clipped by the scroll view's bounds.
                .padding(.vertical, 40)
            }
            .scrollClipDisabled()
            .focusSection()

            if let onCancel {
                Button("Cancel", action: onCancel)
                    .disabled(awaitingInitialProfileFocus)
                    .padding(.top, 8)
                    .focusSection()
                    .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 80)
        .overlay(alignment: .topTrailing) {
            if let onOpenSettings {
                HStack {
                    Spacer()
                    Button(action: onOpenSettings) {
                        Label("Settings", systemImage: "gearshape")
                            .labelStyle(.iconOnly)
                    }
                    .plozzGlassPillButton(shape: .circle)
                    .buttonBorderShape(.circle)
                    .accessibilityIdentifier("profile-picker-settings")
                    .disabled(awaitingInitialProfileFocus)
                }
                .padding(.horizontal, ProfilePickerLayout.rowPadding)
                .padding(.top, 32)
                .focusSection()
                .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))
            }
        }
        .disabled(isTransitioning)
        .background {
            ProfilePickerFocusEntry(isPending: awaitingInitialProfileFocus) {
                if let id = defaultFocusID { focus = .profile(id) }
            }
            .id(isTransitioning)
        }
        .onChange(of: isTransitioning) { _, covered in
            focus = nil
            if !covered { hasFocusedProfile = false }
        }
        .onChange(of: focus) { _, target in
            if case .profile? = target {
                hasFocusedProfile = true
            }
        }
        .backgroundPreferenceValue(TileCentersKey.self) { centers in
            GeometryReader { proxy in
                ProfileBackgroundGradient(
                    profile: backgroundProfile,
                    focal: focalPoint(centers: centers, proxy: proxy)
                )
            }
            .ignoresSafeArea()
        }
        .environment(palettes)
        .task(id: focusedProfileID) {
            // Debounce: wait for focus to rest before committing the background.
            // If focus moves again the task is cancelled and restarted, so the
            // profiles you sweep past never get a chance to fade in — only the
            // one you actually pause on does. Focusing the "Add" tile (nil) keeps
            // the last settled wash rather than snapping away.
            guard let id = focusedProfileID else { return }
            do { try await Task.sleep(for: backgroundSettleDelay) } catch { return }
            settledProfileID = id
        }
        .onAppear(perform: prefetchAvatars)
    }

    /// Warm the decoded-image cache for every profile photo as soon as the picker
    /// appears, so the tiles' `FallbackAsyncImage` seeds synchronously and the
    /// photos pop in with no neutral-placeholder gap. Cheap and fire-and-forget.
    private func prefetchAvatars() {
        #if canImport(UIKit)
        for profile in profiles {
            guard
                let raw = profile.avatarImageURL?.trimmingCharacters(in: .whitespaces),
                !raw.isEmpty,
                let url = URL(string: raw)
            else { continue }
            ArtworkImageCache.shared.prefetch(url, variant: .posterCard)
        }
        #endif
    }
}

private struct ProfilePickerFocusEntry: UIViewControllerRepresentable {
    let isPending: Bool
    let onReady: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    /// Read so that coming to the front schedules again, announced or not.
    @Environment(\.scenePhase) private var scenePhase

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        _ = scenePhase
        controller.onReady = isPending && isEnabled ? onReady : nil
        controller.schedule()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.stop()
    }

    final class Controller: UIViewController {
        var onReady: (() -> Void)?
        private var appeared = false
        private var requested = false
        private var displayLink: CADisplayLink?
        private var crossedFrame = false

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(schedule),
                name: UIScene.didActivateNotification, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(schedule),
                name: UIWindow.didBecomeKeyNotification, object: nil
            )
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
            schedule()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            schedule()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            appeared = false
            stopFrames()
        }

        private var isReady: Bool {
            appeared && !requested && onReady != nil
                && viewIfLoaded?.window?.isKeyWindow == true
                && viewIfLoaded?.window?.windowScene?.isInFront == true
                && viewIfLoaded?.bounds.isEmpty == false
        }

        @objc func schedule() {
            guard displayLink == nil, isReady else { return }
            let link = CADisplayLink(target: self, selector: #selector(framePresented))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func framePresented() {
            guard isReady else { stopFrames(); return }
            // Cross the presentation commit before handing focus to the new screen.
            guard crossedFrame else { crossedFrame = true; return }
            stopFrames()
            requested = true
            onReady?()
        }

        private func stopFrames() {
            displayLink?.invalidate()
            displayLink = nil
            crossedFrame = false
        }

        func stop() {
            onReady = nil
            stopFrames()
            NotificationCenter.default.removeObserver(self)
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }
}

/// What holds focus in the picker.
///
/// A plain profile id isn't enough now that each column owns two focusable
/// controls: the column has to stay revealed while focus sits on either the tile
/// or its Edit button, and the Add tiles need identities that can't collide with
/// a profile id.
private enum PickerFocus: Hashable {
    case profile(String)
    case edit(String)
    case add
    case addKids
}

/// Collects each profile tile's center point (as an `Anchor`) keyed by profile
/// id, so the background can look up the focused tile's position and pool its
/// color glow there.
private struct TileCentersKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGPoint>] = [:]
    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A single selectable profile tile: a circular avatar with the name beneath it.
///
/// At rest the tile has **no background** — just the avatar and name. On focus a
/// circular liquid-glass surface (the same focused "card" treatment used across
/// the app, reused via `plozzGlassCard`) blooms behind the avatar with 24pt of
/// clearance so it reads as a round halo, and the whole tile lifts with a gentle
/// scale + shadow. The name sits *below* the glass, never inside it. A custom
/// `ButtonStyle` owns focus (with the system focus effect disabled) so there's
/// exactly one focus indicator.
///
/// Deliberately does NOT mark which profile is active. You're on this screen to
/// choose someone; which profile you happened to arrive as isn't information you
/// need, and marking it drew the eye to the least useful tile.
private struct ProfileTile: View {
    let profile: Profile
    let showsLock: Bool
    let isSelected: Bool
    let identity: PINProfileTransition
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ProfileTileLabel(profile: profile, showsLock: showsLock, isSelected: isSelected, identity: identity)
        }
        .plozzCardFocusButtonStyle(
            ProfileTileButtonStyle(), cornerRadius: ProfilePickerLayout.avatarSize / 2,
            contentSuppliesProjection: true
        )
        .plozzCircularFocusStyle()
        .accessibilityLabel(profile.name)
        .accessibilityValue(showsLock ? Text(ProfileLockCopy.title) : Text(verbatim: ""))
        .accessibilityIdentifier("profile-picker-\(profile.id)")
    }
}

/// Focus treatment shared by the profile and "Add" tiles. Owning focus in a
/// `ButtonStyle` — rather than a `.plain` button with a manual overlay — keeps
/// tvOS from also painting its own focus plate, so the tile shows a single,
/// fully custom indicator. The focus scale is applied to the *photo only*
/// (inside `FocusGlassAvatar`); here we just add momentary press feedback to the
/// avatar so the name and active dot keep a constant size.
private struct ProfileTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.profileTilePressed, configuration.isPressed)
    }
}

/// A fixed-size avatar slot that shows the shared liquid-glass focus surface as a
/// **circle** around its content (with `focusPadding` of clearance) only when
/// focused — no background at rest. On focus the *photo* gently scales up toward
/// the halo while the glass stays put; the surrounding text is unaffected. The
/// focused size is always reserved, so focusing never nudges the grid; the glass
/// simply fades in with a soft lift.
private struct FocusGlassAvatar<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.isFocused) private var isFocused
    @Environment(\.profileTilePressed) private var isPressed

    var body: some View {
        CircularFocusHalo(
            isFocused: isFocused,
            isPressed: isPressed,
            diameter: ProfilePickerLayout.avatarSize,
            focusPadding: ProfilePickerLayout.focusPadding,
            avatar: content
        )
    }
}

private struct ProfileTilePressedKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var profileTilePressed: Bool {
        get { self[ProfileTilePressedKey.self] }
        set { self[ProfileTilePressedKey.self] = newValue }
    }
}

/// The label content for a profile tile. Reads `\.isFocused` (the focusable
/// button propagates it) so the name gently emphasises on focus.
private struct ProfileTileLabel: View {
    let profile: Profile
    let showsLock: Bool
    let isSelected: Bool
    let identity: PINProfileTransition

    @Environment(\.isFocused) private var isFocused
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            FocusGlassAvatar {
                ProfileAvatarView(profile: profile, size: ProfilePickerLayout.avatarSize)
                    .matchedGeometryEffect(
                        id: identity.avatarID, in: identity.namespace, isSource: identity.isSource
                    )
            }

            ProfileNameLabel(profile: profile, showsLock: showsLock)
                .font(ProfilePickerLayout.nameFont)
                .foregroundStyle(isFocused || isSelected ? palette.primaryText : palette.secondaryText)
                .lineLimit(1)
                .matchedGeometryEffect(
                    id: identity.nameID, in: identity.namespace, properties: .position, isSource: identity.isSource
                )
        }
    }
}

private struct ProfilePickerDeparture: ViewModifier {
    let isDeparting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isDeparting ? 0 : 1)
            .offset(y: isDeparting && !reduceMotion ? -12 : 0)
    }
}

/// A trailing "create something" tile. Two of these can appear — an ordinary
/// profile and a Kids Profile — mirroring how YouTube offers "Add account" and
/// "Add a kid account" side by side rather than hiding the distinction behind a
/// toggle. Only rendered when the caller passes the matching closure; the launch
/// picker shows neither.
private struct AddProfileTile: View {
    let title: LocalizedStringResource
    let systemImage: String
    /// The plain "Add Profile" tile is the primary action and gets the solid
    /// treatment; the kid variant is deliberately quieter so it doesn't compete.
    let isProminent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            AddProfileTileLabel(title: title, systemImage: systemImage, isProminent: isProminent)
        }
        .plozzCardFocusButtonStyle(
            ProfileTileButtonStyle(), cornerRadius: ProfilePickerLayout.avatarSize / 2,
            contentSuppliesProjection: true
        )
        .plozzCircularFocusStyle()
    }
}

private struct AddProfileTileLabel: View {
    let title: LocalizedStringResource
    let systemImage: String
    let isProminent: Bool

    @Environment(\.isFocused) private var isFocused
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 12) {
            FocusGlassAvatar {
                ZStack {
                    if isProminent {
                        Circle().fill(isFocused ? Color.white : palette.primaryText.opacity(0.9))
                    } else {
                        Circle()
                            .strokeBorder(
                                palette.secondaryText.opacity(isFocused ? 0.9 : 0.5),
                                style: StrokeStyle(lineWidth: 4, dash: [12, 10])
                            )
                    }
                    Image(systemName: systemImage)
                        .font(.system(size: isProminent ? 102 : 88, weight: .semibold))
                        .foregroundStyle(
                            isProminent
                                ? (isFocused ? Color.black : palette.settingsBackground)
                                : (isFocused ? palette.primaryText : palette.secondaryText)
                        )
                }
            }

            VStack(spacing: 8) {
                Text(title)
                    .font(ProfilePickerLayout.nameFont)
                    .foregroundStyle(isFocused ? palette.primaryText : palette.secondaryText)
                    .lineLimit(1)

                // Keep the same vertical rhythm as a profile tile's dot slot.
                Circle().fill(.clear).frame(width: 10, height: 10)
            }
        }
    }
}

/// Shared layout constants so a profile tile and the "Add Profile" tile size
/// identically.
private enum ProfilePickerLayout {
    /// Deliberately large: the avatar IS the target on this screen, and a 10-foot
    /// UI can afford it.
    ///
    /// Sized so five still fit without scrolling, which is the common household
    /// count. tvOS reserves ~60pt of title-safe inset per side, leaving ~1800 of
    /// a 1920 screen, and everything below has to live inside that:
    ///
    ///     5×(256 + 2×24) + 4×36 + 2×40 = 1520 + 144 + 80 = 1744
    ///
    /// The halo's clearance is NOT the place to find room — shrinking it made
    /// the focus ring read as a thin rim instead of a halo. The gaps and the row
    /// inset give way first; past that, growing the avatar trades the fifth tile
    /// for size. Change these together rather than one at a time.
    static let avatarSize: CGFloat = 256
    /// Clearance between the avatar and the circular focus glass — the visible
    /// "padding" the focus halo adds around the avatar when selected.
    ///
    /// This is what makes focus read as a *halo* rather than an outline, so it
    /// scales with the avatar instead of absorbing the layout budget.
    static let focusPadding: CGFloat = 24
    /// The reserved avatar-slot size (avatar + focus clearance on each side).
    static let slot: CGFloat = avatarSize + focusPadding * 2
    /// Sized against the avatar so five still fit without scrolling; the slack
    /// the smaller avatar frees goes back into breathing room rather than being
    /// hoarded.
    static let tileSpacing: CGFloat = 36
    /// Row inset, inside the tvOS title-safe area.
    static let rowPadding: CGFloat = 40
    /// Deliberately generous for a 10-foot screen: the name is read at a glance
    /// from a sofa, and it's the only text on the tile.
    static let nameFont: Font = .system(size: 34, weight: .semibold)
}
#endif
