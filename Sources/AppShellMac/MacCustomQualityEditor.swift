#if os(macOS)
import CoreModels
import EnginePlozzigenMac
import SwiftUI

struct MacDetailQualityMenu: View {
    let support: StreamingQualitySupport
    @Binding var selection: StreamingQuality
    @State private var editing: StreamingQuality?

    var body: some View {
        HStack(spacing: 6) {
            Text("Quality")
            Menu {
                MacQualityChoices(support: support, selection: $selection, editing: $editing)
            } label: {
                Text(selection.title)
            }
            .accessibilityLabel("Quality")
            .accessibilityValue(Text(selection.title))
            .help(Text(selection.title))
        }
        .sheet(item: $editing) { quality in
            MacCustomQualityEditor(quality: quality, support: support) { selection = $0 }
        }
    }
}

struct MacCustomQualityEditor: View {
    let support: StreamingQualitySupport
    let apply: (StreamingQuality) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: StreamingQualityDraft
    @FocusState private var editingBitrate: Bool

    init(quality: StreamingQuality, support: StreamingQualitySupport, apply: @escaping (StreamingQuality) -> Void) {
        self.support = support
        self.apply = apply
        _draft = State(initialValue: StreamingQualityDraft(quality: quality))
    }

    var body: some View {
        let quality = try? draft.validatedQuality()
        let error = draft.validationError?.userMessage ?? quality.flatMap { support.validationMessage(for: $0) }
        MacProviderSheet(title: Text("Custom quality"), height: support.notice == nil ? 168 : 224, groupedForm: true) {
            Section {
                Picker("Maximum resolution", selection: $draft.maximumHeight) {
                    ForEach(support.heights, id: \.self) { height in
                        Text(verbatim: "\(height)p").tag(height)
                    }
                }
                TextField("Total bitrate (Kbps)", text: $draft.bitrateKbps)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($editingBitrate)
                    .onSubmit { submit(quality) }
            } footer: {
                if let error {
                    Label { Text(error) } icon: { Image(systemName: "exclamationmark.circle") }
                        .foregroundStyle(.red)
                } else if let bytes = quality?.estimatedBytesPerHour {
                    Text("About \(bytes.formatted(.byteCount(style: .file))) per hour")
                }
                if let notice = support.notice { Text(notice) }
            }
        } actions: {
            Button("Apply") { submit(quality) }
            .macProviderPrimary()
            .disabled(error != nil || quality == nil)
        }
        .onAppear { editingBitrate = true }
    }

    private func submit(_ quality: StreamingQuality?) {
        guard let quality, support.validationMessage(for: quality) == nil else { return }
        dismiss()
        apply(quality)
    }
}
#endif
