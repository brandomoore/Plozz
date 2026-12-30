#if os(iOS)
import SwiftUI
import CoreUI
import FeatureSyncSetup

extension View {
    func syncPrimaryButtonStyle() -> some View {
        plozzActionButton()
    }
}

@MainActor
struct SyncSetupSASConfirmView: View {
    let code: String
    let onResult: (Bool) -> Void

    var body: some View {
        ScrollView {
            SetupCodeComparisonView(code: SyncPairingSAS.grouped(code), onResult: onResult)
                .frame(maxWidth: 520)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }
}
#endif
