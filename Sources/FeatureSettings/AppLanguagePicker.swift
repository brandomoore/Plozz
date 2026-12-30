#if canImport(SwiftUI)
import SwiftUI
import Foundation
import CoreModels
import CoreUI

struct AppLanguagePicker: View {
    @Bindable var model: AppLanguageSettingsModel
    var isCategoryRow = false
    @Environment(\.locale) private var locale
    #if os(tvOS)
    @State private var showingFeedback = false
    @Environment(SettingsNavigationModel.self) private var navigation: SettingsNavigationModel?
    #endif

    private var languages: [AppLanguage] { AppLanguage.available() }

    private var displayedLanguageCode: String? {
        if case let .explicit(code) = model.language { return code }
        let preferred = Bundle.preferredLocalizations(
            from: Bundle.main.localizations,
            forPreferences: [locale.identifier]
        ).first
        guard let preferred, preferred != "Base", preferred != "en" else {
            return nil
        }
        return preferred
    }

    private var translationIssueURL: URL? {
        guard let code = displayedLanguageCode else { return nil }
        var components = URLComponents(
            string: "https://github.com/thatcube/Plozz/issues/new"
        )
        components?.queryItems = [
            URLQueryItem(name: "title", value: "[Translation] \(code): "),
            URLQueryItem(
                name: "body",
                value: """
                Language: \(code)
                Screen:
                Current wording:
                Better wording:
                Why (optional):
                """
            ),
            URLQueryItem(name: "labels", value: "translation"),
        ]
        return components?.url
    }

    @ViewBuilder
    private var languageMenu: some View {
        #if os(tvOS)
        SettingsMenuRow(
            title: "Language", value: label(for: model.language),
            icon: isCategoryRow ? "globe" : nil
        ) {
            languageOptions
        }
        .settingsSearchAnchor("language")
        #else
        Menu {
            languageOptions
        } label: {
            menuLabel
        }
        .menuStyle(.button)
        .settingsSearchAnchor("language")
        #endif
    }

    @ViewBuilder
    private var languageOptions: some View {
        Picker("Language", selection: $model.language) {
            ForEach(languages) { language in
                label(for: language).tag(language)
            }
        }
        #if os(tvOS)
        if isCategoryRow, translationIssueURL != nil {
            Button("Send Feedback") {
                navigation?.select(.language)
                navigation?.restoringSidebar = true
                showingFeedback = true
            }
            .accessibilityIdentifier("settings-language-feedback")
        }
        #endif
    }

    private var menuLabel: some View {
        Label {
            label(for: model.language)
        } icon: {
            Image(systemName: "globe")
        }
    }

    private func label(for language: AppLanguage) -> Text {
        guard let endonym = language.endonym else {
            return Text(AppLanguage.systemOptionTitle)
        }
        if case let .explicit(code) = language, AppLanguage.isInProgress(code) {
            return Text(verbatim: endonym) + Text(verbatim: "  ") + Text("(in progress)")
        }
        return Text(verbatim: endonym)
    }

    var body: some View {
        #if os(tvOS)
        if isCategoryRow {
            languageMenu
                .settingsCategoryFocus(.language)
                .accessibilityLabel(Text("Language"))
                .accessibilityValue(label(for: model.language))
                .plozzSheet(isPresented: $showingFeedback, onDismiss: {
                    navigation?.restoreCategoryFocus()
                }) {
                    VStack(spacing: 24) {
                        if let translationIssueURL {
                            translationFeedback(for: translationIssueURL)
                        }
                        Button("Close") { showingFeedback = false }
                            .accessibilityIdentifier("settings-language-feedback-close")
                    }
                    .padding(36)
                }
        } else {
            detailContent
        }
        #else
        detailContent
        #endif
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            languageMenu

            if languages.count == 1 {
                Text("Plozz is only available in English for now. More languages are on the way.")
                    .settingsHelperText()
            }

            if let translationIssueURL {
                #if os(tvOS)
                translationFeedback(for: translationIssueURL)
                #else
                Link(destination: translationIssueURL) {
                    Label("Send Feedback", systemImage: "exclamationmark.bubble")
                }
                #endif
            }
        }
    }

    #if os(tvOS)
    private func translationFeedback(for url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Send Feedback")
                .font(.headline)
            SettingsQRCode(string: url.absoluteString, correctionLevel: .medium)
                .frame(width: 180, height: 180)
        }
    }
    #endif
}
#endif
