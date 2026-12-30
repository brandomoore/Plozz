#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureLiveTV
import FeatureProfiles
import FeatureSettings
import Foundation
import SwiftUI

struct PlozziOSFirstRunView: View {
    let step: PlozziOSAppModel.FirstRunStep?
    let appModel: PlozziOSAppModel
    let systemColorScheme: ColorScheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedStep: PlozziOSAppModel.FirstRunStep
    @State private var direction: OnboardingNavigationDirection = .forward
    @State private var lastPlexSelection: PlexHomeUsersModel.PendingPlexUserSelection?

    init(
        step: PlozziOSAppModel.FirstRunStep?,
        appModel: PlozziOSAppModel,
        systemColorScheme: ColorScheme
    ) {
        self.step = step
        self.appModel = appModel
        self.systemColorScheme = systemColorScheme
        _displayedStep = State(initialValue: step ?? .confirmProfile)
    }

    var body: some View {
        ZStack {
            stepContent
                .id(displayedStep)
                .geometryGroup()
                .transition(
                    OnboardingPageMotion.transition(
                        direction: direction,
                        reduceMotion: reduceMotion
                    )
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .prepareSeerrSetup(appModel.seerService)
        .onChange(of: step) { _, newStep in
            guard let newStep, newStep != displayedStep else { return }
            direction = newStep.order >= displayedStep.order ? .forward : .backward
            withAnimation(OnboardingPageMotion.animation(reduceMotion: reduceMotion)) {
                displayedStep = newStep
            }
        }
        .onChange(of: appModel.plexHomeUsers.pendingPlexUserSelection) { _, selection in
            if let selection { lastPlexSelection = selection }
        }
        .task {
            lastPlexSelection = appModel.plexHomeUsers.pendingPlexUserSelection
        }
        .scrollContentBackground(.hidden)
        .background { AppBackground(palette: palette) }
        .guidePreparationOverlay(
            model: appModel.guidePreparation, presenter: appModel.transientStatusPresenter,
            palette: palette
        )
        .offlineStatusOverlay(appModel: appModel, palette: palette)
        .environment(\.themePalette, palette)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .toolbarBackground(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private var stepContent: some View {
        switch displayedStep {
        case .plexUser:
            if let selection = appModel.plexHomeUsers.pendingPlexUserSelection
                ?? lastPlexSelection {
                PlozziOSPlexUserSelectionView(appModel: appModel, selection: selection)
            }
        case .libraries:
            if let selection = appModel.pendingLibrarySelection {
                PlozziOSLibrarySelectionView(
                    appModel: appModel, accountIDs: selection.accountIDs, hostsGuideProgress: false
                )
            }
        case .confirmProfile:
            PlozziOSFirstProfileView(appModel: appModel)
        case .seerr:
            ProfileSeerrSetupView(
                seer: appModel.seerService,
                profile: appModel.profiles.activeProfile,
                onSelect: { user in
                    appModel.setSeerrUser(
                        user,
                        for: appModel.profiles.activeProfileID
                    )
                },
                onContinue: appModel.completeFirstRunSeerrSetup
            )
        case .theme:
            NavigationStack {
                PlozziOSThemeWelcomeView(
                    theme: appModel.settings.theme,
                    onContinue: appModel.finishFirstRunThemeSelection
                )
            }
        }
    }

    private var palette: ThemePalette {
        ThemePalette.palette(
            for: appModel.settings.theme.theme,
            systemColorScheme: systemColorScheme
        )
    }
}

private struct PlozziOSFirstProfileView: View {
    let appModel: PlozziOSAppModel
    @State private var editing = false

    private var profile: Profile { appModel.profiles.activeProfile }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 32) {
                    VStack(spacing: 16) {
                        PlozziOSProfileAvatar(profile: profile, size: 128)

                        Button("Edit") { editing = true }
                            .plozzActionButton(role: .secondary)
                            .controlSize(.large)
                            .accessibilityHint("Rename this profile or change its picture")
                    }

                    VStack(spacing: 12) {
                        Text(profile.name)
                            .font(.largeTitle.bold())

                        VStack(spacing: 4) {
                            Text("Almost all settings are saved per profile.")
                            Text("You can add more profiles in Settings.")
                        }
                        .plozzForeground(.secondary)
                        .multilineTextAlignment(.center)
                    }

                    Button {
                        appModel.confirmFirstRunProfile()
                    } label: {
                        Text("Continue").plozzPageActionLabel()
                    }
                    .plozzPageActionButton()
                }
                .frame(maxWidth: 520)
                .padding(.horizontal, 24)
                .padding(.vertical, 40)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
        }
        .plozzSheet(isPresented: $editing) {
            NavigationStack {
                PlozziOSProfileEditorHost(
                    appModel: appModel,
                    editingProfile: profile,
                    canDelete: false,
                    onFinished: { editing = false }
                )
            }
        }
    }

}

struct PlozziOSThemeWelcomeView: View {
    @Bindable var theme: ThemeSettingsModel
    @Environment(\.colorScheme) private var colorScheme
    let onContinue: () -> Void

    var body: some View {
        let palette = ThemePalette.palette(for: theme.theme, systemColorScheme: colorScheme)
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 28) {
                    Text("Theme for this profile")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)

                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150), spacing: 14)],
                        spacing: 14
                    ) {
                        ForEach(AppTheme.pickerOrder) { option in
                            PreviewCard(
                                title: option.displayName, isSelected: theme.theme == option,
                                accent: palette.accent, compact: true, swatchHeight: 62,
                                titleLineLimit: nil, cornerRadius: MobileSettingsMetrics.previewCardCornerRadius,
                                contentInset: MobileSettingsMetrics.previewCardInset,
                                action: { theme.theme = option }
                            ) {
                                ThemeSwatch(theme: option, cornerRadius: MobileSettingsMetrics.previewContentCornerRadius, compact: true)
                            }
                            .accessibilityLabel(Text(option.displayName))
                            .accessibilityAddTraits(theme.theme == option ? .isSelected : [])
                        }
                    }

                    Toggle("Gradient Backgrounds", isOn: $theme.gradientEnabled)
                        .toggleStyle(SettingsSwitchToggleStyle())

                    Button(action: onContinue) {
                        Text("Continue").plozzPageActionLabel()
                    }
                    .plozzPageActionButton()
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 24)
                .padding(.vertical, 48)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .background { AppBackground(palette: palette) }
        .environment(\.gradientBackgroundsEnabled, theme.gradientEnabled)
        .environment(\.themePalette, palette)
        .toolbarBackground(.hidden, for: .navigationBar)
    }
}

struct PlozziOSProfileAvatar: View {
    let profile: Profile
    let size: CGFloat

    var body: some View {
        ProfileAvatarView(profile: profile, size: size)
    }
}

#endif
