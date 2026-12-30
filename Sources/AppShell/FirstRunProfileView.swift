#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles

struct FirstRunProfileView: View {
    @Bindable var appState: AppState
    @State private var editing = false
    @FocusState private var focus: Field?

    private enum Field { case confirm, edit }

    private var profile: Profile { appState.profilesModel.activeProfile }

    var body: some View {
        VStack(spacing: 44) {
            Spacer(minLength: 0)

            VStack(spacing: 28) {
                ProfileAvatarView(profile: profile, size: 220)
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)

                VStack(spacing: 14) {
                    displayName
                        .font(.largeTitle.weight(.bold))
                        .multilineTextAlignment(.center)

                    VStack(spacing: 6) {
                        Text("Almost all settings are saved per profile.")
                        Text("You can add more profiles in Settings.")
                    }
                    .font(.body)
                    .plozzForeground(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 24) {
                Button {
                    editing = true
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                .plozzActionButton(role: .secondary)
                .focused($focus, equals: .edit)

                Button {
                    appState.confirmFirstRunProfile()
                } label: {
                    Text("Looks good")
                }
                .plozzActionButton()
                .focused($focus, equals: .confirm)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .defaultFocus($focus, .confirm)
        .onAppear { focus = .confirm }
        .onExitCommand { appState.confirmFirstRunProfile() }
        .plozzSheet(isPresented: $editing) {
            ProfileEditorView(
                editingProfile: profile,
                canDelete: false,
                photoSourceAccounts: appState.accountsProviders.navigationAccounts,
                plexHomeUsersFetcher: { await appState.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                onSave: { draft in
                    appState.profileFlow.saveProfile(draft)
                    editing = false
                    focus = .confirm
                },
                onCancel: {
                    editing = false
                    focus = .confirm
                }
            )
        }
    }

    private var displayName: Text {
        let name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? Text("Your Profile") : Text(verbatim: name)
    }

}
#endif
