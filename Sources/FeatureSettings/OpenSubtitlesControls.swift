#if canImport(SwiftUI)
import CoreUI
import OpenSubtitlesService
import SwiftUI

public struct OpenSubtitlesSettingsLink: View {
    private let profileID: String
    @Binding private var enabled: Bool

    public init(profileID: String, enabled: Binding<Bool>) {
        self.profileID = profileID
        _enabled = enabled
    }

    public var body: some View {
        if let service = OpenSubtitlesClient.configured {
            SettingsPageLink {
                ProviderPage(service: service.scoped(to: profileID), enabled: $enabled)
                    .id(profileID)
            } label: {
                SettingsDisclosureLabel {
                    Text(verbatim: "OpenSubtitles")
                } value: {
                    enabled ? Text("On") : Text("Off")
                }
            }
            #if os(tvOS)
            .buttonStyle(SettingsFormButtonStyle())
            #else
            .settingsActionRow()
            #endif
        }
    }

    private struct ProviderPage: View {
        let service: OpenSubtitlesClient
        @Binding var enabled: Bool

        var body: some View {
            GroupedSettingsPage(verbatim: "OpenSubtitles", backIdentifier: "opensubtitles-back") {
                SettingsSectionGroup {
                    SettingsDescribedControl {
                        Toggle("Use OpenSubtitles", isOn: $enabled)
                    } description: {
                        Text("Send the playing title or release name and your subtitle language to OpenSubtitles.")
                    }
                    if enabled {
                        ViewerAccount(service: service)
                    }
                }
            }
        }
    }

    private struct ViewerAccount: View {
        let service: OpenSubtitlesClient
        @State private var signedIn = false
        @State private var error: LocalizedStringResource?

        var body: some View {
            Group {
                if signedIn {
                    Button("Disconnect OpenSubtitles") {
                        do { try service.signOut(); signedIn = false; error = nil }
                        catch { self.error = "Couldn't disconnect the OpenSubtitles account." }
                    }
                    .settingsActionRow()
                } else {
                    SettingsDescribedControl {
                        SettingsPageLink {
                            SignInPage(service: service) { signedIn = true; error = nil }
                        } label: {
                            SettingsDisclosureLabel { Text("Sign in to OpenSubtitles") }
                        }
                        #if os(tvOS)
                        .buttonStyle(SettingsFormButtonStyle())
                        #endif
                    } description: {
                        Text("Optional. Use your account's download allowance instead of the guest limit.")
                    }
                }
                if let error { Text(error).foregroundStyle(.secondary) }
            }
            .task {
                do { signedIn = try service.hasViewer() }
                catch { self.error = "Couldn't read the OpenSubtitles account." }
            }
        }

        private struct SignInPage: View {
            let service: OpenSubtitlesClient
            let didSignIn: () -> Void
            @SettingsPageDismiss private var dismiss
            @State private var username = ""
            @State private var password = ""
            @State private var submitting = false
            @State private var error: LocalizedStringResource?
            private var canSubmit: Bool { !username.isEmpty && !password.isEmpty && !submitting }

            var body: some View {
                GroupedSettingsPage(title: "Sign in to OpenSubtitles", backIdentifier: "opensubtitles-sign-in-back") {
                    SettingsSectionGroup {
                        SettingsInputRow("Username", axis: .horizontal) {
                            TextField(text: $username) { Text(verbatim: "") }
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textContentType(.username)
                        }
                        SettingsInputRow("Password", axis: .horizontal) {
                            SecureField(text: $password) { Text(verbatim: "") }
                                .textContentType(.password)
                                .onSubmit { if canSubmit { submitting = true } }
                        }
                    }
                    .disabled(submitting)
                    if let error { Text(error).plozzForeground(.secondary) }
                    Button { submitting = true } label: {
                        if submitting { ProgressView() }
                        else { Text("Sign In").frame(maxWidth: .infinity).plozzPageActionLabel() }
                    }
                    .plozzPageActionButton()
                    .disabled(!canSubmit)
                }
                .task(id: submitting) {
                    guard submitting else { return }
                    defer { if !Task.isCancelled { submitting = false } }
                    do {
                        try await service.signIn(username: username, password: password)
                        try Task.checkCancellation()
                        password = ""
                        dismiss()
                        didSignIn()
                    } catch {
                        guard !Task.isCancelled else { return }
                        password = ""
                        self.error = "Couldn't sign in to OpenSubtitles. Check your username and password and try again."
                    }
                }
            }
        }
    }
}
#endif
