#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

public struct SonosSettingsEntry: View {
    @State private var model: SonosSettingsModel
    @State private var showsProfiles: Bool
    @State private var isChangingRoom = false
    @SettingsPageDismiss private var dismiss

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
        Group {
            if showsProfiles {
                SonosProfilesPage(model: model, onFind: changeRoom, onRemoveRoom: removeRoom)
            } else {
                SonosStartFlowView(
                    model: model, onProfiles: showProfiles, onDone: { dismiss() },
                    onCancel: isChangingRoom ? showProfiles : nil)
            }
        }
        .settingsSearchAnchor("sonos-sound-profiles")
    }

    private func showProfiles() {
        model.stopSearching()
        isChangingRoom = false
        showsProfiles = true
    }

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
