#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct SelectThemeView: View {
    @Bindable var appState: AppState
    var setupBack: (() -> Void)? = nil
    var onContinue: () -> Void
    /// The environment inside a fullScreenCover can report a stale color scheme. Resolve the
    /// system theme with the device value from the root.
    var deviceColorScheme: ColorScheme
    @FocusState private var focus: Field?

    private enum Field: Hashable {
        case theme(AppTheme)
        case continueButton
    }

    private var selectedTheme: AppTheme { appState.profileSettings.themeModel.theme }

    private var livePalette: ThemePalette {
        ThemePalette.palette(for: selectedTheme, systemColorScheme: deviceColorScheme)
    }

    var body: some View {
        VStack(spacing: 40) {
            Spacer(minLength: 0)

            Text("Theme for this profile")
                .font(.largeTitle.weight(.bold))
                .multilineTextAlignment(.center)

            HStack(alignment: .top, spacing: 28) {
                ForEach(AppTheme.pickerOrder) { theme in
                    themeCard(theme)
                }
            }
            .frame(maxWidth: 1500)
            .focusSection()

            ZStack {
                Button {
                    onContinue()
                } label: {
                    Text("Continue")
                }
                .plozzActionButton()
                .focused($focus, equals: .continueButton)
            }
            .frame(maxWidth: .infinity)
            .focusSection()
            .padding(.top, 8)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AppBackground(palette: livePalette).ignoresSafeArea() }
        .environment(\.colorScheme, livePalette.isLight ? .light : .dark)
        .onAppear { focus = .theme(selectedTheme) }
        .onExitCommand(perform: setupBack ?? onContinue)
    }

    // MARK: Theme card

    @ViewBuilder
    private func themeCard(_ theme: AppTheme) -> some View {
        ThemeOptionCard(
            theme: theme,
            isSelected: theme == selectedTheme,
            accent: livePalette.accent,
            action: { appState.profileSettings.themeModel.theme = theme }
        )
        .focused($focus, equals: .theme(theme))
    }
}

#endif
