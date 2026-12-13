#if os(iOS)
import AppRuntime
import CarPlay
import CoreModels
import CoreNetworking
import Observation

@MainActor @Observable
private final class CarPlayLaunchState {
    static let shared = CarPlayLaunchState()
    var profiles: ProfilesModel?
}

@objc(PlozzCarPlaySceneDelegate)
@MainActor
public final class PlozziOSCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPSessionConfigurationDelegate {
    public static func prepare(profiles: ProfilesModel?) {
        CarPlayLaunchState.shared.profiles = profiles
    }

    private weak var interface: CPInterfaceController?
    private var configuration: CPSessionConfiguration?
    private var connection = UUID()
    private var preparation: Task<Void, Never>?
    private var rendered: Menu?
    let videoPlayback = PlozziOSCarPlayVideoPlayback()
    private(set) var model: PlozziOSAppModel?

    var canBrowseVideo: Bool {
        Self.canBrowseVideo(in: configuration)
    }

    static func canBrowseVideo(in configuration: CPSessionConfiguration?) -> Bool {
        guard #available(iOS 26.4, *) else { return false }
        // Playable rows request system video presentation, which can fall back to Now Playing.
        return configuration != nil
    }

    var authorization: String? {
        guard interface != nil, let model else { return nil }
        return Self.authorization(for: model, connection: connection)
    }

    static func authorization(for model: PlozziOSAppModel, connection: UUID) -> String? {
        guard model.allowsHomeContentAccess, !model.isChangingOfflineMode,
              !model.syncSetup.needsOnboardingChoice, model.initialSetupRestoration.phase == .hidden,
              !(model.crashReportingController.isConfigured && model.crashReporting.needsConsent),
              model.plexHomeUsers.plexReauthentication == nil, model.plexHomeUsers.pendingPlexUserSelection == nil
        else { return nil }
        let hidden = model.settings.homeVisibility.visibility.disabledKeys.sorted()
        return ([connection.uuidString, String(model.profiles.selectionGeneration),
                 model.navigationLibrariesScopeKey, model.accountsProviders.liveTVAuthorizationID,
                 String(model.profiles.activeProfile.isKids)] + hidden).map { "\($0.utf8.count):\($0)" }.joined()
    }

    func isCurrent(_ authorization: String) -> Bool { self.authorization == authorization }

    public func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                         didConnect interfaceController: CPInterfaceController) {
        connection = UUID()
        interface = interfaceController
        configuration = CPSessionConfiguration(delegate: self)
        if #available(iOS 26.4, *), let configuration {
            PlozzLog.app.info("CarPlay connected: video supported=\(configuration.supportsVideoPlayback)")
        }
        watch(connection)
    }

    public func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                         didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        guard interface === interfaceController else { return }
        connection = UUID()
        videoPlayback.stop()
        preparation?.cancel()
        preparation = nil
        interface = nil
        configuration = nil
        rendered = nil
        model = nil
    }

    private struct Menu: Equatable {
        let authorization: String?
        let music: Bool
        let video: Bool
        let live: Bool
    }

    private func watch(_ id: UUID) {
        guard connection == id, interface != nil else { return }
        withObservationTracking {
            if model == nil, ReleaseChannelLaunch.shared.isReady, let profiles = CarPlayLaunchState.shared.profiles {
                model = PlozziOSProcessComposition.appModel.value { PlozziOSAppModel(profilesModel: profiles) }
            }
            updateMenu()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch(id) }
        }
    }

    private func updateMenu() {
        guard let interface else { return }
        let scope = authorization
        let music = model?.music?.availability.hasMusic == true && model?.isOfflineMode == false
        let live = model.map { !$0.isOfflineMode && PlozziOSTabShell.configuredDestinations(appModel: $0).contains(.liveTV) } ?? false
        let menu = Menu(authorization: scope, music: music, video: canBrowseVideo, live: live)
        let previous = rendered
        guard menu != previous else { return }
        if scope != previous?.authorization || (previous?.video == true && !menu.video)
            || (previous?.live == true && !menu.live) {
            videoPlayback.stop()
        }
        if scope != rendered?.authorization {
            preparation?.cancel()
            if let model { model.music?.configure(appModel: model) }
            if let model, let scope, !model.isOfflineMode {
                preparation = Task { [weak self] in
                    guard self?.isCurrent(scope) == true else { return }
                    await model.music?.probe(appModel: model)
                }
            }
        }
        rendered = menu
        var rows: [CPListItem] = []
        if let scope {
            func add(_ title: String, _ symbol: String, _ make: @escaping (PlozziOSCarPlaySceneDelegate) -> CPTemplate) {
                let item = CPListItem(text: title, detailText: nil, image: UIImage(systemName: symbol))
                item.accessoryType = .disclosureIndicator
                item.handler = { [weak self] _, done in
                    defer { done() }
                    guard let self, self.isCurrent(scope), self.rendered == menu else { return }
                    self.push(make(self))
                }
                rows.append(item)
            }
            if menu.video { add(String(localized: "Home"), "house") { $0.videoRoot(.home) } }
            if menu.music { add(String(localized: "Music"), "music.note") { $0.musicRoot() } }
            if menu.video {
                add(String(localized: "Library"), "books.vertical") { $0.videoRoot(.library) }
                if menu.live { add(String(localized: "Live TV"), "tv") { $0.videoRoot(.liveTV) } }
                add(String(localized: "Search"), "magnifyingglass") { $0.videoRoot(.search) }
            }
        }
        let sections = rows.isEmpty ? [] : [CPListSection(items: rows)]
        if let previous, previous.authorization == menu.authorization,
           previous.video == menu.video, previous.live == menu.live, !previous.music && menu.music,
           let root = interface.rootTemplate as? CPListTemplate {
            root.updateSections(sections)
            return
        }
        let root = CPListTemplate(title: "Plozz", sections: sections)
        root.emptyViewTitleVariants = [scope == nil ? String(localized: "Open Plozz on iPhone to continue.") :
            String(localized: "No playable media available.")]
        if interface.presentedTemplate != nil { interface.dismissTemplate(animated: false, completion: Self.finished) }
        interface.setRootTemplate(root, animated: false, completion: Self.finished)
    }

    func push(_ template: CPTemplate) {
        guard authorization != nil else { return }
        interface?.pushTemplate(template, animated: true, completion: Self.finished)
    }

    func showFailure(_ message: LocalizedStringResource = "Couldn’t load this item.") {
        guard let interface, authorization != nil, interface.presentedTemplate == nil else { return }
        let dismiss = CPAlertAction(title: String(localized: "OK"), style: .default) { [weak self] _ in
            self?.interface?.dismissTemplate(animated: true, completion: Self.finished)
        }
        interface.presentTemplate(CPAlertTemplate(titleVariants: [String(localized: message)],
                                                 actions: [dismiss]), animated: true, completion: Self.finished)
    }

    private static func finished(_ success: Bool, _ error: Error?) {
        if !success { PlozzLog.app.error("CarPlay template transition failed") }
    }
}
#endif
