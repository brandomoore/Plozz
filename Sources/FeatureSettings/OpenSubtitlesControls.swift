#if canImport(SwiftUI)
import CoreUI
import OpenSubtitlesService
import SwiftUI

public struct OpenSubtitlesControls: View {
    private let profileID: String
    @Binding private var enabled: Bool

    public init(profileID: String, enabled: Binding<Bool>) {
        self.profileID = profileID
        _enabled = enabled
    }

    public var body: some View {
        if let service = OpenSubtitlesClient.configured {
            SettingsDescribedControl {
                Toggle("Search OpenSubtitles", isOn: $enabled)
            } description: {
                Text("Send the playing title or release name and your subtitle language to OpenSubtitles.")
            }
            if enabled {
                ViewerAccount(service: service.scoped(to: profileID)).id(profileID)
            }
        }
    }

    private struct ViewerAccount: View {
        let service: OpenSubtitlesClient
        @State private var signedIn = false
        @State private var editing = false
        @State private var username = ""
        @State private var password = ""
        @State private var submitting = false
        @State private var error: LocalizedStringResource?

        var body: some View {
            Group {
                if signedIn {
                    Button("Disconnect OpenSubtitles") {
                        do { try service.signOut(); signedIn = false; error = nil }
                        catch { self.error = "Couldn't disconnect the OpenSubtitles account." }
                    }
                } else if editing {
                    TextField("OpenSubtitles username", text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(.username)
                    SecureField("Password", text: $password).textContentType(.password)
                    Button("Sign In") { submitting = true }
                        .disabled(username.isEmpty || password.isEmpty || submitting)
                        .task(id: submitting) {
                            guard submitting else { return }
                            defer { if !Task.isCancelled { submitting = false } }
                            do {
                                try await service.signIn(username: username, password: password)
                                signedIn = true; editing = false; username = ""; password = ""; error = nil
                            } catch {
                                guard !Task.isCancelled else { return }
                                password = ""
                                self.error = "Couldn't sign in to OpenSubtitles. Check your username and password and try again."
                            }
                        }
                    Button("Cancel") { editing = false; submitting = false; password = ""; error = nil }
                } else {
                    SettingsDescribedControl {
                        Button("Sign in to OpenSubtitles") { editing = true }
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
    }
}
#endif
