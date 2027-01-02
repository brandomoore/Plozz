#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

struct ServerProviderChoices: View {
    var showOptions: (() -> Void)?
    let onSelect: (ProviderKind) -> Void

    var body: some View {
        let rows = SetupSourceChoice.rows(
            includeSubsonic: AppReleaseChannel.current.isBeta && showOptions != nil,
            includeOptions: showOptions != nil
        )
        SettingsSectionGroup {
            ForEach(rows, id: \.self) { choice in row(choice) }
        }
        if AppReleaseChannel.current.isBeta && showOptions == nil {
            SettingsSectionGroup { row(.provider(.subsonic)) }
        }
    }

    private func row(_ choice: SetupSourceChoice) -> some View {
        Button {
            switch choice {
            case .provider(let provider): onSelect(provider)
            case .options: showOptions?()
            }
        } label: {
            HStack(spacing: 16) {
                switch choice {
                case .provider(let provider):
                    ProviderBrandMark(provider: provider, size: 40).accessibilityHidden(true)
                    Text(verbatim: provider.displayName)
                case .options:
                    SetupOptionsMark(size: 40)
                    Text("Setup Options")
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier(choice.accessibilityIdentifier)
    }
}

#endif
