#if os(iOS)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct PlozziOSParentalPINSettingsView: View {
    let appModel: PlozziOSAppModel

    @State private var isSettingPIN = false
    @State private var confirmRemove = false
    @State private var saveFailed = false

    private var hasPIN: Bool { appModel.profiles.parentalPIN != nil }

    var body: some View {
        List {
            SettingsSectionGroup {
                Button {
                    isSettingPIN = true
                } label: {
                    HStack {
                        Label {
                            Text(hasPIN
                                ? KidsProfileCopy.parentalPINChange
                                : KidsProfileCopy.parentalPINCreate)
                        } icon: {
                            Image(systemName: hasPIN ? "lock.fill" : "lock.open")
                        }
                        Spacer()
                        Text(hasPIN ? ProfileLockCopy.on : ProfileLockCopy.off)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .settingsActionRow()

                if hasPIN {
                    Button(role: .destructive) {
                        confirmRemove = true
                    } label: {
                        Label {
                            Text(KidsProfileCopy.parentalPINRemove)
                        } icon: {
                            Image(systemName: "lock.slash")
                        }
                    }
                    .settingsActionRow()
                }
            } footer: {
                Text(KidsProfileCopy.parentalPINExplanation)
            }
        }
        .settingsPageSurface()
        .navigationTitle(Text(KidsProfileCopy.parentalPIN))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $isSettingPIN) {
            ParentalPINSetupView(
                isReplacing: hasPIN,
                onComplete: { pin in
                    guard appModel.profiles.setParentalPIN(pin) else { return false }
                    isSettingPIN = false
                    return true
                },
                onCancel: { isSettingPIN = false }
            )
        }
        .alert(
            Text(KidsProfileCopy.parentalPINRemove),
            isPresented: $confirmRemove
        ) {
            Button(role: .destructive) {
                saveFailed = !appModel.profiles.setParentalPIN(nil)
            } label: {
                Text(KidsProfileCopy.parentalPINRemove)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KidsProfileCopy.parentalPINRemoveDetail)
        }
        .alert("Couldn't save changes", isPresented: $saveFailed) {
            Button("OK", role: .cancel) {}
        }
    }
}
#endif
