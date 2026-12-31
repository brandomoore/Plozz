#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import CoreModels
import CoreUI

struct HeroForegroundRepresentable: UIViewRepresentable {
    let model: HeroForegroundModel
    let neighbours: [HeroForegroundModel]
    let logoFallbacks: [String: @Sendable () async -> URL?]
    let logoReferences: [String: [ArtworkReference]]
    let backgroundSample: HeroBackgroundSample?
    let metadataVisible: Bool
    var logoSize: HeroLogoSize = .default
    var textSize: HeroTextSize = .default
    let width: CGFloat
    let height: CGFloat

    func makeCoordinator() -> HeroForegroundCoordinator { HeroForegroundCoordinator() }

    func makeUIView(context: Context) -> HeroForegroundUIView {
        let view = HeroForegroundUIView()
        view.logoSize = logoSize
        view.textSize = textSize
        view.appTextScale = context.environment.plozzHeroBaseTextScale
        view.semanticContentAttribute =
            context.environment.layoutDirection == .rightToLeft
            ? .forceRightToLeft
            : .forceLeftToRight
        context.coordinator.view = view
        context.coordinator.locale = context.environment.locale
        context.coordinator.logoFallbacks = logoFallbacks
        context.coordinator.logoReferences = logoReferences
        context.coordinator.updateArtworkPolicy(context.environment.plozzArtworkPolicy)
        context.coordinator.configure(width: width, height: height)
        context.coordinator.prepare(neighbours, current: model)
        context.coordinator.apply(model, metadataVisible: metadataVisible, backgroundSample: backgroundSample)
        return view
    }

    func updateUIView(_ uiView: HeroForegroundUIView, context: Context) {
        uiView.logoSize = logoSize
        uiView.textSize = textSize
        uiView.appTextScale = context.environment.plozzHeroBaseTextScale
        uiView.semanticContentAttribute =
            context.environment.layoutDirection == .rightToLeft
            ? .forceRightToLeft
            : .forceLeftToRight
        context.coordinator.view = uiView
        context.coordinator.locale = context.environment.locale
        context.coordinator.logoFallbacks = logoFallbacks
        context.coordinator.logoReferences = logoReferences
        context.coordinator.updateArtworkPolicy(context.environment.plozzArtworkPolicy)
        context.coordinator.configure(width: width, height: height)
        context.coordinator.prepare(neighbours, current: model)
        context.coordinator.apply(model, metadataVisible: metadataVisible, backgroundSample: backgroundSample)
    }

    static func dismantleUIView(_ uiView: HeroForegroundUIView, coordinator: HeroForegroundCoordinator) {
        uiView.stopContinuousUpdates()
        coordinator.cancelLoads()
    }
}

@MainActor
final class HeroForegroundCoordinator {
    weak var view: HeroForegroundUIView?
    var locale: Locale = .current

    private var appliedModel: HeroForegroundModel?
    private var appliedLocale: Locale?
    private var appliedMetadataVisible = true
    private var appliedBackgroundSample: HeroBackgroundSample?
    private var configuredWidth: CGFloat = 0
    private var configuredHeight: CGFloat = 0

    private struct LogoKey: Hashable {
        let itemID: String
        let references: [ArtworkReference]
    }

    private var prepared: [String: HeroForegroundModel] = [:]
    private var appliedLogoKey: LogoKey?
    private var warmedLogos: [LogoKey: HeroUIKitLogo] = [:]
    private var displayedLogo: HeroUIKitLogo?
    private var loadTasks: [LogoKey: Task<Void, Never>] = [:]

    var logoFallbacks: [String: @Sendable () async -> URL?] = [:]
    var logoReferences: [String: [ArtworkReference]] = [:]
    private var artworkPolicy = ArtworkPresentationPolicy(area: .home)

    func updateArtworkPolicy(_ policy: ArtworkPresentationPolicy) {
        guard artworkPolicy != policy else { return }
        artworkPolicy = policy
        cancelLoads()
        warmedLogos.removeAll()
        appliedModel = nil
        appliedLogoKey = nil
    }

    func configure(width: CGFloat, height: CGFloat) {
        guard width != configuredWidth || height != configuredHeight else { return }
        configuredWidth = width
        configuredHeight = height
        view?.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view?.setNeedsLayout()
    }

    private func logoKey(for model: HeroForegroundModel) -> LogoKey {
        LogoKey(itemID: model.itemID, references: logoReferences[model.itemID]
                ?? model.logoURL.map { [.remote($0)] } ?? [])
    }

    func prepare(_ neighbours: [HeroForegroundModel], current: HeroForegroundModel) {
        let keep = Set((neighbours + [current]).map { logoKey(for: $0) })
        let ids = Set(keep.map(\.itemID))
        prepared = prepared.filter { ids.contains($0.key) }
        warmedLogos = warmedLogos.filter { keep.contains($0.key) }
        for (key, task) in loadTasks where !keep.contains(key) {
            task.cancel()
            loadTasks[key] = nil
        }
        for model in neighbours {
            prepared[model.itemID] = model
            warmLogo(for: logoKey(for: model))
        }
    }

    func apply(_ model: HeroForegroundModel, metadataVisible: Bool, backgroundSample: HeroBackgroundSample? = nil) {
        guard let view else { return }
        let key = logoKey(for: model)
        let unchanged = appliedModel == model && appliedLogoKey == key && appliedMetadataVisible == metadataVisible
            && appliedLocale == locale && appliedBackgroundSample == backgroundSample
        guard !unchanged else { return }

        let slideChanged = appliedModel?.itemID != model.itemID
        let hit = prepared[model.itemID] == model
        appliedLogoKey = key
        appliedModel = model
        appliedLocale = locale
        view.contentLocale = locale
        appliedMetadataVisible = metadataVisible
        appliedBackgroundSample = backgroundSample
        prepared[model.itemID] = model
        // Better artwork for the same title replaces its logo only once it has loaded.
        displayedLogo = warmedLogos[key] ?? (slideChanged ? nil : displayedLogo)

        HeroForegroundDiagnostics.emit(
            "apply id=\(model.itemID) slideChanged=\(slideChanged) \(hit ? "HIT" : "MISS")"
        )
        HeroForegroundDiagnostics.measure("update") {
            view.apply(
                model,
                logo: displayedLogo?.matchingBackground(backgroundSample),
                metadataVisible: metadataVisible,
                slideChanged: slideChanged
            )
        }
        warmLogo(for: key)
    }

    private func warmLogo(for key: LogoKey) {
        guard !artworkPolicy.settings.usesPlainTextTitles, warmedLogos[key] == nil, loadTasks[key] == nil else { return }
        let fallback = logoFallbacks[key.itemID]
        guard !key.references.isEmpty || fallback != nil else { return }
        let policy = artworkPolicy
        loadTasks[key] = Task { [weak self] in
            let logo = await HeroUIKitLogoRenderer.render(
                references: key.references,
                asyncFallbackURL: fallback,
                priority: .userInitiated,
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            )
            guard !Task.isCancelled, let self, self.artworkPolicy == policy else { return }
            self.loadTasks[key] = nil
            guard let logo else { return }
            self.warmedLogos[key] = logo
            if self.appliedLogoKey == key {
                self.displayedLogo = logo
                self.view?.setLogo(logo.matchingBackground(self.appliedBackgroundSample), for: key.itemID)
            }
        }
    }

    func cancelLoads() {
        for task in loadTasks.values { task.cancel() }
        loadTasks.removeAll()
    }
}
#endif
