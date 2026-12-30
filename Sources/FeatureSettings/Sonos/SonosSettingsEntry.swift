#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

/// Where Sonos settings is reached from: Start before a room is chosen, the sound profiles page after.
///
/// Link it as a row on the Settings page that lists the audio and integration settings.
public struct SonosSettingsEntry: View {
    @State private var model: SonosSettingsModel
    @State private var showsProfiles: Bool
    /// The search was started from the profiles page, so leaving it goes back there.
    @State private var isChangingRoom = false
    @SettingsPageDismiss private var dismiss

    /// `namespace` is the Plozz profile's id (`nil` for the primary profile), as for the other settings stores.
    public init(
        namespace: String? = nil,
        discovery: any SonosDiscovering = SonosClient(),
        control: any SonosControlling = SonosClient(),
        store: (any SonosSoundProfilesStoring)? = nil,
        defaults: UserDefaults = .standard
    ) {
        let model = SonosSettingsModel(
            discovery: discovery, control: control,
            store: store ?? SonosSoundProfilesStore(defaults: defaults, namespace: namespace),
            disabledStore: SonosDisabledProfiles(defaults: defaults, namespace: namespace))
        _model = State(initialValue: model)
        _showsProfiles = State(initialValue: model.hasRoom)
    }

    public var body: some View {
        if showsProfiles {
            SonosProfilesPage(model: model, onFind: changeRoom, onRemoveRoom: removeRoom)
        } else {
            SonosStartFlowView(
                model: model, onProfiles: showProfiles, onDone: { dismiss() },
                onCancel: isChangingRoom ? showProfiles : nil)
        }
    }

    private func showProfiles() {
        model.stopSearching()
        isChangingRoom = false
        showsProfiles = true
    }

    /// The room stays chosen until another one is.
    private func changeRoom() {
        model.find()
        isChangingRoom = true
        showsProfiles = false
    }

    private func removeRoom() {
        model.removeRoom()
        isChangingRoom = false
        showsProfiles = false
    }
}

extension View {
    /// Asks before the speaker is forgotten. Shared by the Apple TV and the iPhone page.
    func sonosRemovalConfirmation(isPresented: Binding<Bool>, onRemove: @escaping () -> Void) -> some View {
        confirmationDialog("Remove Sonos?", isPresented: isPresented, titleVisibility: .visible) {
            Button("Remove Sonos", role: .destructive, action: onRemove)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Plozz will no longer show this speaker’s volume or change its sound. Your sound profiles are kept.")
        }
    }
}
#endif
