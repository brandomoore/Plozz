#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct ParentalPINDetailView: View {
    let context: SettingsContext

    @Environment(\.themePalette) private var palette
    @State private var isSettingPIN = false
    @State private var confirmRemove = false

    private var hasPIN: Bool { context.hasParentalPIN }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                SettingsPageHeader(
                    KidsProfileCopy.parentalPIN,
                    subtitle: KidsProfileCopy.parentalPINExplanation
                )

                SettingsPanel {
                    VStack(spacing: 14) {
                        Button {
                            isSettingPIN = true
                        } label: {
                            SettingsRowLabel(
                                icon: hasPIN ? "lock.fill" : "lock.open",
                                title: hasPIN
                                    ? KidsProfileCopy.parentalPINChange
                                    : KidsProfileCopy.parentalPINCreate
                            ) {
                                Text(hasPIN ? ProfileLockCopy.on : ProfileLockCopy.off)
                                    .settingsRowSecondary()
                            }
                        }
                        .settingsWorkspaceEntry()

                        if hasPIN {
                            Button(role: .destructive) {
                                confirmRemove = true
                            } label: {
                                Label {
                                    Text(KidsProfileCopy.parentalPINRemove)
                                } icon: {
                                    Image(systemName: "lock.slash")
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .tvOSFocusSection()
                }
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
        .settingsPageDestination(isPresented: $isSettingPIN) {
            ParentalPINSetupView(
                isReplacing: hasPIN,
                onComplete: { pin in
                    context.onSetParentalPIN(pin)
                    isSettingPIN = false
                },
                onCancel: { isSettingPIN = false }
            )
            .toolbar(.hidden, for: .tabBar)
        }
        .alert(
            Text(KidsProfileCopy.parentalPINRemove),
            isPresented: $confirmRemove
        ) {
            Button(role: .destructive) {
                context.onSetParentalPIN(nil)
            } label: {
                Text(KidsProfileCopy.parentalPINRemove)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KidsProfileCopy.parentalPINRemoveDetail)
        }
    }
}
#endif
