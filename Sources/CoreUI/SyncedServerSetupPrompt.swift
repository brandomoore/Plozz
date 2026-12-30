#if os(iOS)
import CoreModels
import SwiftUI

public struct SyncedServerSetupPrompt: View {
    private let descriptor: SyncedAccountDescriptor
    private let palette: ThemePalette
    private let onSignIn: () -> Void
    private let onUseOtherDevice: () -> Void
    private let onNotNow: () -> Void

    public init(
        descriptor: SyncedAccountDescriptor,
        palette: ThemePalette,
        onSignIn: @escaping () -> Void,
        onUseOtherDevice: @escaping () -> Void,
        onNotNow: @escaping () -> Void
    ) {
        self.descriptor = descriptor
        self.palette = palette
        self.onSignIn = onSignIn
        self.onUseOtherDevice = onUseOtherDevice
        self.onNotNow = onNotNow
    }

    private var originName: String? {
        let n = descriptor.originDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (n?.isEmpty ?? true) ? nil : n
    }

    private var originIcon: String {
        switch descriptor.originDeviceKind {
        case "tv": return "appletv.fill"
        case "pad": return "ipad"
        case "phone": return "iphone"
        case "mac": return "desktopcomputer"
        default: return "display"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            ProviderBrandMark(
                provider: descriptor.provider, size: 76,
                mediaShareTransport: descriptor.mediaShareTransportKind
            )
                .padding(.top, 32)

            Text("Add “\(descriptor.serverName)”?")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
                .padding(.top, 18)
                .padding(.horizontal, 24)

            Text(originName.map { "You’re already signed in on \($0). Add it here?" }
                 ?? "You’re already signed in on another device. Add it here?")
                .font(.subheadline)
                .plozzForeground(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.horizontal, 28)

            VStack(spacing: 12) {
                if descriptor.provider.permitsCredentialTransfer {
                    Button(action: onUseOtherDevice) {
                        Group {
                            if let originName {
                                Text("Auto Sign In with \(Image(systemName: originIcon)) \(originName)")
                            } else {
                                Text("Auto Sign In from Other Device")
                            }
                        }
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.onAccent)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button(action: onSignIn) {
                    Text(descriptor.provider.permitsCredentialTransfer ? "Sign In Manually" : "Sign In")
                        .fontWeight(.semibold)
                        .foregroundStyle(palette.primaryText)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button("Not Now", action: onNotNow)
                    .font(.subheadline)
                    .plozzForeground(.secondary)
                    .padding(.top, 4)
            }
            .controlSize(.large)
            .tint(palette.accent)
            .padding(.top, 28)
            .padding(.horizontal, 24)

            Spacer(minLength: 0)
        }
        .padding(.bottom, 24)
        .presentationDetents([.height(430)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }
}
#endif
