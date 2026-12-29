import CoreSecureStore
import SwiftUI

package struct FanartKeyEditor: View {
    package static var available: Bool { FanartKeys.project != nil }
    @State private var draft = ""
    @State private var saved = false
    @State private var failed = false
    private let canEdit: () -> Bool

    package init(canEdit: @escaping () -> Bool = { true }) {
        self.canEdit = canEdit
    }

    package var body: some View {
        SecureField("Fanart.tv Personal Key", text: $draft)
            .privacySensitive()
            .autocorrectionDisabled()
            #if os(iOS) || os(tvOS)
            .textInputAutocapitalization(.never)
            #endif
            .onAppear { saved = FanartKeys.personal != nil }
            .onDisappear { draft = "" }
        if failed {
            Text("Couldn’t update the key. Try again.")
                .foregroundStyle(.red)
        }
        Button(saved ? "Replace Key" : "Save Key") { update(trimmed) }
            .disabled(trimmed.isEmpty)
        if saved {
            Button("Remove Key", role: .destructive) { update(nil) }
        }
    }

    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func update(_ key: String?) {
        guard canEdit() else { return }
        do {
            try FanartKeys.update(key)
            saved = key != nil
            draft = ""
            failed = false
        } catch {
            failed = true
        }
    }
}
