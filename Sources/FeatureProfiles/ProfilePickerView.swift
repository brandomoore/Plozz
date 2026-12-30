#if os(tvOS)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

public struct ProfilePickerView: View {
    public static var avatarSize: CGFloat { ProfilePickerLayout.avatarSize }
    public static var nameFont: Font { ProfilePickerLayout.nameFont }
    private let profiles: [Profile]
    private let activeProfileID: String?
    private let title: LocalizedStringResource
    private let onSelect: (Profile) -> Void
    private let onAddProfile: (() -> Void)?
    private let onEditProfile: ((Profile) -> Void)?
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


    @FocusState private var focus: PickerFocus?
    @State private var hasFocusedProfile = false

    private var focusedProfileID: String? {
        switch focus {
        case let .profile(id), let .edit(id): return id
        default: return nil
        }
    }
    @State private var settledProfileID: String?
    @State private var palettes = ProfileBackgroundPalettes()

    private let backgroundSettleDelay: Duration = .milliseconds(300)
    private var backgroundProfile: Profile? {
        let id = settledProfileID ?? defaultFocusID
        return profiles.first { $0.id == id } ?? profiles.first
    }

    private var defaultFocusID: String? {
        profiles.first { $0.id == selectedForReturnID }?.id
            ?? profiles.first { $0.id == activeProfileID }?.id ?? profiles.first?.id
    }

    private var awaitingInitialProfileFocus: Bool {
        !profiles.isEmpty && !hasFocusedProfile
    }

    private func focalPoint(centers: [String: Anchor<CGPoint>], proxy: GeometryProxy) -> UnitPoint {
        let id = settledProfileID ?? defaultFocusID
        guard let id, let anchor = centers[id] else { return .center }
        let point = proxy[anchor]
        let size = proxy.size
        guard size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: point.x / size.width, y: point.y / size.height)
    }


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
        .disabled(!isRevealed)
        .animation(.easeOut(duration: 0.15), value: isRevealed)
    }

    public var body: some View {
        VStack(spacing: 48) {
            Text(title)
                .font(.system(size: 56, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .modifier(ProfilePickerDeparture(isDeparting: isClearingForHandoff))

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
            guard let id = focusedProfileID else { return }
            do { try await Task.sleep(for: backgroundSettleDelay) } catch { return }
            settledProfileID = id
        }
        .onAppear(perform: prefetchAvatars)
    }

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

private enum PickerFocus: Hashable {
    case profile(String)
    case edit(String)
    case add
    case addKids
}

private struct TileCentersKey: PreferenceKey {
    static let defaultValue: [String: Anchor<CGPoint>] = [:]
    static func reduce(value: inout [String: Anchor<CGPoint>], nextValue: () -> [String: Anchor<CGPoint>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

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

private struct ProfileTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.profileTilePressed, configuration.isPressed)
    }
}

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

private struct AddProfileTile: View {
    let title: LocalizedStringResource
    let systemImage: String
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

                Circle().fill(.clear).frame(width: 10, height: 10)
            }
        }
    }
}

private enum ProfilePickerLayout {
    static let avatarSize: CGFloat = 256
    static let focusPadding: CGFloat = 24
    static let slot: CGFloat = avatarSize + focusPadding * 2
    static let tileSpacing: CGFloat = 36
    static let rowPadding: CGFloat = 40
    static let nameFont: Font = .system(size: 34, weight: .semibold)
}
#endif
