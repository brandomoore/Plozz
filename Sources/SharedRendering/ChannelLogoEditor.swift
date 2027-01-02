import CoreModels
import SwiftUI

@MainActor @Observable
public final class ChannelLogoEditor {
    let original: URL?
    let save: @MainActor (URL?) -> Void
    var address: String

    var url: URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              LiveTVChannelMetadataOverride.acceptsLogo(url) else { return nil }
        return url
    }

    public init(original: URL?, save: @escaping @MainActor (URL?) -> Void) {
        self.original = original
        self.save = save
        address = original?.absoluteString ?? ""
    }
}

public extension View {
    func channelLogoEditor(_ editor: Binding<ChannelLogoEditor?>) -> some View {
        alert("Logo", isPresented: Binding(
            get: { editor.wrappedValue != nil },
            set: { if !$0 { editor.wrappedValue = nil } }
        ), presenting: editor.wrappedValue) { edit in
            @Bindable var edit = edit
            TextField("https://", text: $edit.address)
            .autocorrectionDisabled()
            #if os(iOS) || os(tvOS)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            #endif
            Button("Save") {
                if let url = edit.url { edit.save(url) }
            }
            .disabled(edit.url == nil)
            if edit.original != nil { Button("Reset") { edit.save(nil) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}
