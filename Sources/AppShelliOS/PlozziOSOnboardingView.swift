#if os(iOS)
import CoreModels
import CoreUI
import FeatureSettings
import SwiftUI

@MainActor
struct PlozziOSOnboardingView: View {
    @Environment(\.themePalette) private var palette
    let appModel: PlozziOSAppModel
    @State private var addProvider: OnboardingProvider?
    @State private var showReceive = false
    @State private var showOptions = false
    @State private var showAddShare = false

    var body: some View {
        ZStack {
            AppBackground(palette: palette)
            GeometryReader { geo in
                ScrollView {
                    VStack(spacing: 32) {
                        Spacer(minLength: geo.size.height * (AppReleaseChannel.current.isBeta ? 0.02 : 0.08))
                        header
                        providerList
                        optionsButton
                        Spacer(minLength: 32)
                    }
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .frame(minHeight: geo.size.height)
                }
            }
        }
        .plozzFullScreenCover(item: $addProvider) { wrapped in
            AddServerView(appModel: appModel, initialProvider: wrapped.kind)
        }
        .plozzSheet(isPresented: $showOptions) {
            NavigationStack {
                SetupOptionsView(syncEnabled: Binding(
                    get: { appModel.syncSetup.preferredSyncEnabled },
                    set: appModel.setFirstRunSyncEnabled
                )) { showReceive = true }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showOptions = false }
                    }
                }
                .plozzFullScreenCover(isPresented: $showReceive) {
                    PlozziOSSyncSetupReceiveView(appModel: appModel) { showReceive = false }
                }
            }
        }
        .plozzFullScreenCover(isPresented: $showAddShare) {
            PlozziOSUnifiedAddShareView(appModel: appModel)
        }
    }

    private var header: some View {
        VStack(spacing: 14) {
            PlozzOnboardingLogo()
                .frame(width: 184, height: 88)
            Text("Free forever and open source.")
                .font(.subheadline)
                .foregroundStyle(palette.secondaryText)
        }
    }

    private var providerList: some View {
        ServerProviderChoices { provider in
            if provider == .mediaShare {
                showAddShare = true
            } else {
                addProvider = OnboardingProvider(kind: provider)
            }
        }
    }

    private var optionsButton: some View {
        Button {
            showOptions = true
        } label: {
            Label("Setup Options", systemImage: "slider.horizontal.3")
                .plozzPageActionLabel()
        }
        .plozzPageActionButton(role: .secondary)
        .controlSize(.large)
        .tint(palette.accent)
    }
}

private struct OnboardingProvider: Identifiable {
    let kind: ProviderKind
    var id: String { kind.rawValue }
}
#endif
