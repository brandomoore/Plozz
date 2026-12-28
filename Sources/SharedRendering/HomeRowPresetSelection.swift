#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package extension HomeSectionCatalogModel {
    static func failureMessage(server: String, error: AppError) -> Text {
        if error == .serverUnreachable { return Text("\(server) is offline.") }
        if case .profilePINRequired = error { return Text(error.userMessage) }
        if error.requiresSignIn { return Text("Sign in to \(server) again.") }
        return Text("Couldn't load rows from \(server).")
    }
}

package struct HomeRowPresetSelection: View {
    let visibility: HomeLibraryVisibilityModel
    @Binding var pending: HomeRowCustomization.Defaults?

    package init(visibility: HomeLibraryVisibilityModel, pending: Binding<HomeRowCustomization.Defaults?>) {
        self.visibility = visibility
        _pending = pending
    }

    package var body: some View {
        Picker("Preset", selection: Binding(
            get: { visibility.rowPreset },
            set: { proposed in
                if proposed != visibility.rowPreset, proposed != .custom { pending = proposed }
            }
        )) {
            if visibility.rowPreset == .custom {
                Text("Custom").tag(HomeRowCustomization.Defaults.custom).disabled(true)
            }
            Text("Match server").tag(HomeRowCustomization.Defaults.matchServer)
            Text("Combined rows").tag(HomeRowCustomization.Defaults.combined)
        }
    }
}

package extension View {
    // Attach to the persistent control, not the transient contents of its menu.
    func homeRowPresetConfirmation(
        _ visibility: HomeLibraryVisibilityModel, pending: Binding<HomeRowCustomization.Defaults?>
    ) -> some View {
        confirmationDialog("Replace your row arrangement?", isPresented: Binding(
            get: { pending.wrappedValue != nil },
            set: { if !$0 { pending.wrappedValue = nil } }
        ), titleVisibility: .visible, presenting: pending.wrappedValue) { preset in
            Button { visibility.useRowDefaults(preset) } label: { Text(preset.title) }
            Button("Cancel", role: .cancel) {}
        } message: { preset in
            if preset == .matchServer { Text("Follow your servers' Home rows.") }
            else { Text("Start with rows across all libraries.") }
        }
    }
}
#endif
