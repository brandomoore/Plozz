#if os(iOS)
import CoreModels
import FeatureProfiles
import Foundation
import SwiftUI
import CoreUI
import UIKit

struct PlozziOSProfileSelectionView: View {
    let appModel: PlozziOSAppModel
    var onSelectionStarted: () -> Void = {}
    let onComplete: () -> Void
    var onCancel: (() -> Void)?

    @State private var selectedProfileID: String?
    @State private var pendingTap: PendingTap?
    @State private var profileOrder: [String] = []
    @State private var hasPresentedAuthorization = false
    @State private var selectionAllowsManagement = false
    @Namespace private var profileIdentity
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PendingTap: Equatable {
        let profileID: String
        let generation: Int
        let startsHomeFlight: Bool
    }

    private var hasPendingAuthorization: Bool {
        appModel.parentalSwitch != nil || appModel.lockedSwitch != nil
            || appModel.plexHomeUsers.pendingPlexPINRequest != nil
    }

    private var isCheckingOnPicker: Bool {
        pendingTap == nil && selectedProfileID != nil && !hasPresentedAuthorization
            && appModel.parentalSwitch == nil && appModel.lockedSwitch == nil
            && appModel.plexHomeUsers.pendingPlexPINRequest != nil
            && appModel.plexHomeUsers.plexPINEntryAvailability == .checking
    }

    private var presentsAuthorization: Bool {
        pendingTap == nil && selectedProfileID != nil
            && !isCheckingOnPicker && (hasPresentedAuthorization || hasPendingAuthorization)
    }

    private var selectedProfile: Profile? {
        appModel.profiles.profiles.first { $0.id == selectedProfileID }
    }

    private var displayedProfiles: [Profile] {
        let recent = appModel.profiles.profilesByRecency
        let byID = Dictionary(uniqueKeysWithValues: recent.map { ($0.id, $0) })
        let retainedIDs = Set(profileOrder)
        return profileOrder.compactMap { byID[$0] } + recent.filter { !retainedIDs.contains($0.id) }
    }

    private var pickerManager: PlozziOSAppModel? {
        let canManage = selectedProfileID == nil
            ? !appModel.managementRequiresParentalPIN : selectionAllowsManagement
        return canManage ? appModel : nil
    }

    private var selectionCompleted: Bool {
        pendingTap == nil && selectedProfileID != nil
            && selectedProfileID == appModel.profiles.activeProfileID
            && !hasPendingAuthorization
            && !appModel.activeProfileNeedsUnlock
            && !appModel.mustChooseProfile
    }

    private var authorization: PlozziOSProfileAccessGateView? {
        guard presentsAuthorization else { return nil }
        return PlozziOSProfileAccessGateView(appModel: appModel, profile: selectedProfile) {
            selectedProfileID = nil
            hasPresentedAuthorization = false
        }
    }

    var body: some View {
        PlozziOSProfilePickerView(
            profiles: displayedProfiles,
            activeProfileID: appModel.profiles.activeProfileID,
            onSelect: { profile in
                guard selectedProfileID == nil else { return }
                if onCancel != nil, profile.id == appModel.profiles.activeProfileID,
                   appModel.isActiveProfileAuthorized {
                    onComplete()
                    return
                }
                onSelectionStarted()
                profileOrder = displayedProfiles.map(\.id)
                selectionAllowsManagement = !appModel.managementRequiresParentalPIN
                selectedProfileID = profile.id
                hasPresentedAuthorization = false
                pendingTap = PendingTap(
                    profileID: profile.id, generation: appModel.profiles.selectionGeneration,
                    startsHomeFlight: appModel.canStartHomeFlightOnTap(for: profile)
                )
            },
            manager: pickerManager,
            onCancel: onCancel,
            onCancelVerification: isCheckingOnPicker ? {
                guard isCheckingOnPicker else { return }
                selectedProfileID = nil
                appModel.plexHomeUsers.cancelPlexPIN()
            } : nil,
            identityNamespace: profileIdentity,
            selectedProfileID: selectedProfileID,
            authorization: authorization,
            centersSelection: pendingTap?.startsHomeFlight ?? (selectionCompleted && !hasPresentedAuthorization),
            showsPINLock: appModel.accountsProviders.profileShowsPINLock,
            offlineMode: appModel.isOfflineModeAvailable ? Binding(
                get: { appModel.isOfflineMode },
                set: { enabled in Task { await appModel.setOfflineMode(enabled) } }
            ) : nil,
            isChangingOfflineMode: appModel.isChangingOfflineMode
        )
        .allowsHitTesting(selectedProfileID == nil || isCheckingOnPicker || presentsAuthorization)
        .offlineStatusOverlay(appModel: appModel, palette: palette, isEnabled: !presentsAuthorization)
        .background { AppBackground(palette: palette).ignoresSafeArea() }
        .background {
            if let tap = pendingTap {
                ProfilePickerPresentationObserver(startsDuringPresentation: false) {
                    guard pendingTap == tap else { return }
                    pendingTap = nil
                    guard appModel.profiles.selectionGeneration == tap.generation,
                          selectedProfile?.id == tap.profileID else { selectedProfileID = nil; return }
                    appModel.cancelProfileLockPrompt()
                    appModel.cancelParentalSwitch()
                    appModel.selectProfile(tap.profileID)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: presentsAuthorization)
        .onChange(of: presentsAuthorization) { _, presented in
            if presented { hasPresentedAuthorization = true }
        }
        .onChange(of: selectionCompleted) { _, completed in
            if completed { onComplete() }
        }
        .onChange(of: selectedProfile?.id) { _, id in
            if id == nil { pendingTap = nil; selectedProfileID = nil; hasPresentedAuthorization = false }
        }
    }
}

struct PlozziOSProfilePickerView: View {
    let profiles: [Profile]
    let activeProfileID: String
    let onSelect: (Profile) -> Void
    var manager: PlozziOSAppModel?
    var onCancel: (() -> Void)?
    var onCancelVerification: (() -> Void)?
    var identityNamespace: Namespace.ID?
    var selectedProfileID: String?
    var authorization: PlozziOSProfileAccessGateView?
    private var isCovered: Bool { authorization != nil }
    var centersSelection = false
    var showsPINLock: (Profile) -> Bool = { $0.showsPINLock }
    var offlineMode: Binding<Bool>?
    var isChangingOfflineMode = false

    @State private var isEditing = false
    @State private var route: Route?
    @State private var hasAppeared = false
    @State private var hasRevealedProfiles = false
    @State private var showsVerificationProgress = false
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.plozziOSPickerFlight) private var hostedFlight
    @State private var localFlight = PlozziOSProfileAvatarFlight()
    private var avatarFlight: PlozziOSProfileAvatarFlight { hostedFlight ?? localFlight }
    private var hasFlight: Bool { selectedProfileID != nil && avatarFlight.profileID == selectedProfileID }
    @Namespace private var localIdentityNamespace
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Route: Hashable, Identifiable {
        case add(isKids: Bool)
        case edit(profileID: String)
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let layout = PlozziOSProfilePickerLayout(
                    width: geometry.size.width,
                    itemCount: profiles.count + (manager != nil ? 2 : 0),
                    usesAccessibleText: dynamicTypeSize.isAccessibilitySize
                )
                ScrollView {
                    VStack(spacing: 36) {
                        Text(isEditing
                            ? "Edit Profiles"
                            : (profiles.count > 1 ? "Who’s watching?" : "Profiles"))
                            .font(.title2.weight(.bold))
                            .foregroundStyle(palette.primaryText)
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                            .modifier(PlozziOSProfilePickerHeadingEntrance(
                                isPresented: hasAppeared, isLaunch: onCancel == nil,
                                reduceMotion: reduceMotion
                            ))
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18)) { content in
                                content.opacity(isCovered || (centersSelection && !hasFlight) ? 0 : 1)
                            }

                        PlozziOSProfilePickerGrid(
                            profiles: profiles, layout: layout,
                            showsPINLock: showsPINLock,
                            canManage: manager != nil, isEditing: isEditing,
                            isPresented: onCancel != nil || hasRevealedProfiles,
                            startsDuringPresentation: onCancel != nil,
                            identityNamespace: identityNamespace ?? localIdentityNamespace,
                            selectedProfileID: selectedProfileID,
                            isCovered: isCovered,
                            centersSelection: centersSelection,
                            flight: identityNamespace == nil ? nil : avatarFlight,
                            viewportCenter: CGPoint(
                                x: geometry.frame(in: .global).midX, y: geometry.frame(in: .global).midY
                            ),
                            onSelect: onSelect,
                            onEdit: { route = .edit(profileID: $0.id) },
                            onAdd: { route = .add(isKids: $0) }
                        )
                        .disabled(onCancelVerification != nil)
                    }
                    .frame(maxWidth: layout.contentWidth)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geometry.size.height, alignment: .center)
                    .background {
                        ProfilePickerPresentationObserver(startsDuringPresentation: onCancel != nil) {
                            startEntrance()
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.36)) { content in
                        content.opacity(centersSelection && hasFlight ? 0 : 1)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .accessibilityHidden(centersSelection)
                .overlay {
                    if !hasFlight { centeredCaption }
                }
            }
            .background {
                PlozziOSPickerBackground(palette: palette, gradient: gradientEnabled, reduceMotion: reduceMotion)
                    .ignoresSafeArea()
            }
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
            .overlay {
                if let authorization, let selectedProfileID {
                    authorization
                        .environment(\.pinProfileTransition, PINProfileTransition(
                            profileID: selectedProfileID, namespace: identityNamespace ?? localIdentityNamespace
                        ))
                        .transition(.identity)
                }
            }
            .toolbar(isCovered || manager != nil || offlineMode != nil || onCancel != nil ? .visible : .automatic, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if let cancel = onCancelVerification ?? onCancel, !isEditing, !isCovered, !centersSelection {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark", action: cancel)
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier(onCancelVerification == nil
                                ? "profile-picker-close" : "profile-picker-cancel-verification")
                    }
                }
                if onCancelVerification != nil, showsVerificationProgress {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView().accessibilityLabel("Loading")
                            .accessibilityIdentifier("profile-picker-verifying")
                    }
                } else if (manager != nil || offlineMode != nil), !isCovered, !centersSelection {
                    ToolbarItem(placement: .topBarTrailing) {
                        if isEditing {
                            Button("Done") {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                    isEditing = false
                                }
                            }
                            .accessibilityIdentifier("profile-picker-edit")
                        } else {
                            Menu {
                                if manager != nil {
                                    Button("Edit Profiles", systemImage: "pencil") {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                            isEditing = true
                                        }
                                    }
                                    .accessibilityIdentifier("profile-picker-edit")
                                }
                                if let offlineMode {
                                    Toggle("Offline Mode", systemImage: "wifi.slash", isOn: offlineMode)
                                        .disabled(isChangingOfflineMode)
                                        .accessibilityIdentifier("profile-picker-offline-mode")
                                }
                            } label: {
                                Label("More", systemImage: "ellipsis").labelStyle(.iconOnly)
                            }
                            .accessibilityIdentifier("profile-picker-options")
                            .disabled(onCancelVerification != nil)
                        }
                    }
                }
            }
            .navigationDestination(item: $route) { route in
                destination(for: route)
            }
        }
        .overlay {
            if identityNamespace != nil {
                PlozziOSAvatarFlightSurface(flight: avatarFlight, selected: selectedProfileID,
                    showing: centersSelection, backdrop: UIColor(palette.backgroundBase), reduceMotion: reduceMotion)
                    .accessibilityHidden(true)
                    .overlay { if hasFlight { centeredCaption } }
                    .ignoresSafeArea(.container)
                    .allowsHitTesting(false)
            }
        }
        .task(id: onCancelVerification != nil) {
            showsVerificationProgress = false
            guard onCancelVerification != nil else { return }
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            showsVerificationProgress = true
        }
    }

    @ViewBuilder private var centeredCaption: some View {
        if centersSelection, let profile = profiles.first(where: { $0.id == selectedProfileID }) {
            PlozziOSCenteredProfileCaption(
                profile: profile, showsLock: showsPINLock(profile),
                flightCaptionSpace: hasFlight ? avatarFlight.captionSpace : nil,
                identity: PINProfileTransition(profileID: profile.id, namespace: identityNamespace ?? localIdentityNamespace)
            )
        }
    }

    private struct PlozziOSCenteredProfileCaption: View {
        let profile: Profile
        let showsLock: Bool
        let flightCaptionSpace: CGFloat?
        let identity: PINProfileTransition
        @Environment(\.themePalette) private var palette
        @Environment(\.locale) private var locale
        @State private var showsProgress = false
        @AccessibilityFocusState private var focused: Bool

        var body: some View {
            Color.clear
                .frame(height: identity.avatarSize)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        Group {
                            if let flightCaptionSpace {
                                Color.clear
                                    .frame(height: flightCaptionSpace)
                                    .accessibilityRepresentation { ProfileNameLabel(profile: profile, showsLock: showsLock) }
                            } else {
                                ProfileNameLabel(profile: profile, showsLock: showsLock)
                                    .font(identity.nameFont)
                                    .foregroundStyle(palette.primaryText)
                                    .matchedGeometryEffect(id: identity.nameID, in: identity.namespace, properties: .position)
                            }
                        }
                            .accessibilityFocused($focused)
                        if showsProgress {
                            ProgressView().controlSize(.small).accessibilityLabel("Loading")
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .alignmentGuide(.bottom) { $0[.top] - (flightCaptionSpace == nil ? 10 : 0) }
                }
                .allowsHitTesting(false)
                .task {
                    focused = true
                    do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                    showsProgress = true
                    if UIAccessibility.isVoiceOverRunning {
                        AccessibilityNotification.Announcement(
                            String(localized: "Loading", locale: locale) // l10n:content — spoken immediately
                        ).post()
                    }
                }
        }
    }

    private func startEntrance() {
        guard !hasAppeared else { return }
        guard onCancel == nil, !reduceMotion else {
            hasAppeared = true
            hasRevealedProfiles = true
            return
        }
        withAnimation(
            .smooth(duration: PlozziOSProfilePickerEntrance.headingDuration),
            completionCriteria: .logicallyComplete
        ) {
            hasAppeared = true
        } completion: {
            hasRevealedProfiles = true
        }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        if let manager {
            switch route {
            case let .add(isKids):
                PlozziOSProfileEditorHost(
                    appModel: manager,
                    createsKidsProfile: isKids
                ) {
                    self.route = nil
                    onCancel?()
                }
            case let .edit(profileID):
                PlozziOSProfileSettingsView(appModel: manager, profileID: profileID)
            }
        }
    }
}

typealias PlozziOSProfilePickerLayout = ProfilePickerGridLayout

private struct PlozziOSProfilePickerGrid: View {
    @Environment(\.self) private var environment
    let profiles: [Profile]
    let layout: PlozziOSProfilePickerLayout
    let showsPINLock: (Profile) -> Bool
    let canManage: Bool
    let isEditing: Bool
    let isPresented: Bool
    let startsDuringPresentation: Bool
    let identityNamespace: Namespace.ID
    let selectedProfileID: String?
    let isCovered: Bool
    let centersSelection: Bool
    let flight: PlozziOSProfileAvatarFlight?
    let viewportCenter: CGPoint
    let onSelect: (Profile) -> Void
    let onEdit: (Profile) -> Void
    let onAdd: (Bool) -> Void
    @State private var hasAppeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: layout.columnSpacing, alignment: .top),
                           count: layout.columnCount),
            spacing: 24
        ) {
            ForEach(Array(profiles.enumerated()), id: \.element.id) { position, profile in
                let showsLock = showsPINLock(profile)
                let centered = centersSelection && profile.id == selectedProfileID
                let staticFallback = centered && flight?.profileID != profile.id
                let identity = PINProfileTransition(
                    profileID: isCovered ? "retained-\(profile.id)" : profile.id,
                    namespace: identityNamespace
                )
                Button {
                    if isEditing, canManage {
                        onEdit(profile)
                    } else if selectedProfileID == nil {
                        flight?.prepare(profileID: profile.id, avatarSize: layout.avatarSize,
                                      targetSize: identity.avatarSize, reduceMotion: reduceMotion) { width in
                            let renderer = ImageRenderer(content:
                                ProfileNameLabel(profile: profile, showsLock: showsLock)
                                    .modifier(PlozziOSPickerTileCaption())
                                    .environment(\.self, environment)
                            )
                            renderer.proposedSize = .init(width: width, height: nil)
                            renderer.scale = environment.displayScale
                            return renderer.uiImage
                        }
                        onSelect(profile)
                    }
                } label: {
                    PlozziOSProfilePickerTile(title:
                        ProfileNameLabel(profile: profile, showsLock: showsLock)
                            .matchedGeometryEffect(
                                id: centered ? "retained-\(identity.nameID)" : identity.nameID,
                                in: identity.namespace, properties: .position
                            )
                            .opacity(centered ? 0 : 1)
                    ) {
                        GeometryReader { slot in
                            let frame = staticFallback ? slot.frame(in: .global) : .zero
                            ProfileAvatarView(profile: profile, size: layout.avatarSize)
                                .matchedGeometryEffect(id: identity.avatarID, in: identity.namespace)
                                .animation(nil) { art in
                                    art.scaleEffect(staticFallback ? identity.avatarSize / layout.avatarSize : 1)
                                        .offset(x: staticFallback ? viewportCenter.x - frame.midX : 0,
                                                y: staticFallback ? viewportCenter.y - frame.midY : 0)
                                }
                        }
                        .frame(width: layout.avatarSize, height: layout.avatarSize)
                        .overlay(alignment: .bottomTrailing) {
                            if isEditing {
                                Image(systemName: "pencil.circle.fill")
                                    .font(.title3)
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.black, .white)
                            }
                        }
                    }
                    .background {
                        if let flight {
                            PlozziOSAvatarCaptureMarker(flight: flight, profileID: profile.id)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(profile.name)
                .accessibilityValue(showsLock ? Text(ProfileLockCopy.title) : Text(verbatim: ""))
                .accessibilityIdentifier("profile-picker-\(profile.id)")
                .accessibilityHint(isEditing
                    ? "Opens this profile’s settings" : "Switches to this profile")
                .contextMenu {
                    if canManage {
                        Button("Edit Profile", systemImage: "pencil") { onEdit(profile) }
                    }
                }
                .modifier(PlozziOSProfilePickerEntrance(
                    isPresented: hasAppeared, position: position,
                    profileCount: profiles.count, reduceMotion: reduceMotion
                ))
                .animation(
                    reduceMotion || profile.id == selectedProfileID ? nil : .easeOut(duration: 0.18)
                ) { content in
                    content.opacity(isCovered || (centersSelection && !staticFallback
                        && (centered || flight?.profileID == nil)) ? 0 : 1)
                }
            }
            if canManage, !isEditing {
                PlozziOSProfilePickerAddTile(
                    title: "Add Profile", symbol: "plus", size: layout.avatarSize
                ) { onAdd(false) }
                .modifier(PlozziOSProfilePickerEntrance(
                    isPresented: hasAppeared, position: profiles.count,
                    profileCount: profiles.count, reduceMotion: reduceMotion
                ))
                .opacity(isCovered || (centersSelection && flight?.profileID == nil) ? 0 : 1)
                PlozziOSProfilePickerAddTile(
                    title: KidsProfileCopy.addTile, symbol: "figure.and.child.holdinghands",
                    size: layout.avatarSize
                ) { onAdd(true) }
                .modifier(PlozziOSProfilePickerEntrance(
                    isPresented: hasAppeared, position: profiles.count + 1,
                    profileCount: profiles.count, reduceMotion: reduceMotion
                ))
                .opacity(isCovered || (centersSelection && flight?.profileID == nil) ? 0 : 1)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.36), value: centersSelection)
        .allowsHitTesting(!isCovered && !centersSelection)
        .background {
            ProfilePickerPresentationObserver(
                startsDuringPresentation: startsDuringPresentation, isReady: isPresented
            ) {
                hasAppeared = true
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct ProfilePickerPresentationObserver: UIViewControllerRepresentable {
    let startsDuringPresentation: Bool
    var isReady = true
    let onAppear: () -> Void

    func makeUIViewController(context: Context) -> Observer {
        Observer(startsDuringPresentation: startsDuringPresentation, isReady: isReady, onAppear: onAppear)
    }

    func updateUIViewController(_ controller: Observer, context: Context) {
        controller.startsDuringPresentation = startsDuringPresentation
        controller.onAppear = onAppear
        controller.isReady = isReady
    }

    static func dismantleUIViewController(_ controller: Observer, coordinator: ()) {
        controller.cancelPendingEntrance()
    }

    final class Observer: UIViewController {
        var startsDuringPresentation: Bool
        var onAppear: () -> Void
        var isReady: Bool {
            didSet { resumeIfReady() }
        }
        private var hasStarted = false
        private var isAppearing = false
        private var isPresented = false
        private var displayLink: CADisplayLink?
        private var displayedFrames = 0

        init(startsDuringPresentation: Bool, isReady: Bool = true, onAppear: @escaping () -> Void) {
            self.startsDuringPresentation = startsDuringPresentation
            self.isReady = isReady
            self.onAppear = onAppear
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            isAppearing = true
            resumeIfReady()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isAppearing = true
            isPresented = true
            guard !hasStarted else { return }
            NotificationCenter.default.addObserver(
                self, selector: #selector(sceneDidActivate),
                name: UIScene.didActivateNotification, object: nil
            )
            resumeIfReady()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            cancelPendingEntrance()
        }

        func cancelPendingEntrance() {
            isAppearing = false
            isPresented = false
            displayLink?.invalidate()
            displayLink = nil
            NotificationCenter.default.removeObserver(self)
        }

        @objc private func sceneDidActivate(_ notification: Notification) {
            guard let scene = notification.object as? UIWindowScene,
                  scene === view.window?.windowScene else { return }
            resumeIfReady()
        }

        private func resumeIfReady() {
            guard isReady, !hasStarted else { return }
            if startsDuringPresentation {
                if isAppearing { startEntrance() }
            } else {
                scheduleAfterFirstFrame()
            }
        }

        private func scheduleAfterFirstFrame() {
            guard isReady, isPresented, !hasStarted, displayLink == nil,
                  let window = view.window, !window.isHidden,
                  window.windowScene?.activationState == .foregroundActive else { return }
            displayedFrames = 0
            let link = CADisplayLink(target: self, selector: #selector(frameWillDisplay))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func frameWillDisplay() {
            guard isReady, isPresented, let window = view.window, !window.isHidden,
                  window.windowScene?.activationState == .foregroundActive else {
                displayLink?.invalidate()
                displayLink = nil
                return
            }
            displayedFrames += 1
            if displayedFrames == 2 { startEntrance() }
        }

        private func startEntrance() {
            guard !hasStarted else { return }
            hasStarted = true
            cancelPendingEntrance()
            onAppear()
        }
    }
}

private struct PlozziOSProfilePickerTile<Title: View, Avatar: View>: View {
    let title: Title
    @ViewBuilder var avatar: () -> Avatar

    var body: some View {
        VStack(spacing: 10) {
            avatar()
            title.modifier(PlozziOSPickerTileCaption())
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

private struct PlozziOSPickerTileCaption: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.font(.callout)
            .foregroundStyle(palette.primaryText)
            .multilineTextAlignment(.center)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlozziOSProfilePickerAddTile: View {
    let title: LocalizedStringResource
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button(action: action) {
            PlozziOSProfilePickerTile(title: Text(title)) {
                Circle()
                    .fill(palette.primaryText.opacity(0.06))
                    .overlay { Circle().strokeBorder(palette.primaryText.opacity(0.12), lineWidth: 1) }
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: size * 0.32, weight: .regular))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(width: size, height: size)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

struct PlozziOSProfilePickerHeadingEntrance: ViewModifier {
    let isPresented: Bool
    let isLaunch: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let isVisible = isPresented || !isLaunch || reduceMotion
        content
            .opacity(isVisible ? 1 : 0)
            .scaleEffect(isVisible ? 1 : 0.97)
            .offset(y: isVisible ? 0 : 14)
            .animation(
                !isLaunch || reduceMotion ? nil
                    : .smooth(duration: PlozziOSProfilePickerEntrance.headingDuration),
                value: isPresented
            )
            .accessibilityHidden(!isVisible)
    }
}

struct PlozziOSProfilePickerEntrance: ViewModifier {
    let isPresented: Bool
    let position: Int
    let profileCount: Int
    let reduceMotion: Bool
    @State private var isInteractive = false

    static let initialScale: CGFloat = 0.3
    static let initialOffset: CGFloat = 8
    static let duration: TimeInterval = 0.45
    static let headingDuration: TimeInterval = 0.45
    static func delay(at position: Int, profileCount: Int) -> TimeInterval {
        let interval = min(0.09, 0.45 / Double(max(1, profileCount - 1)))
        return Double(max(0, position)) * interval
    }

    init(isPresented: Bool, position: Int, profileCount: Int, reduceMotion: Bool) {
        self.isPresented = isPresented
        self.position = position
        self.profileCount = profileCount
        self.reduceMotion = reduceMotion
        _isInteractive = State(initialValue: isPresented || reduceMotion)
    }

    func body(content: Content) -> some View {
        let delay = Self.delay(at: position, profileCount: profileCount)
        content
            .opacity(isPresented || reduceMotion ? 1 : 0)
            .scaleEffect(isPresented || reduceMotion ? 1 : Self.initialScale)
            .offset(y: isPresented || reduceMotion ? 0 : Self.initialOffset)
            .animation(
                reduceMotion ? nil : .smooth(duration: Self.duration)
                    .delay(isPresented ? delay : 0),
                value: isPresented
            )
            .allowsHitTesting(reduceMotion || (isPresented && isInteractive))
            .accessibilityHidden(!reduceMotion && (!isPresented || !isInteractive))
            .task(id: isPresented) {
                guard isPresented else { isInteractive = false; return }
                guard !isInteractive else { return }
                if !reduceMotion {
                    do {
                        try await Task.sleep(for: .seconds(delay))
                    } catch { return }
                }
                isInteractive = true
            }
    }
}
#endif
