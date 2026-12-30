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
        context.coordinator.prepare(neighbours)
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
        context.coordinator.prepare(neighbours)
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

    private var generation = 0

    private var prepared: [String: HeroForegroundModel] = [:]
    private var warmedLogos: [String: HeroUIKitLogo] = [:]
    private var loadTasks: [String: Task<Void, Never>] = [:]

    var logoFallbacks: [String: @Sendable () async -> URL?] = [:]
    var logoReferences: [String: [ArtworkReference]] = [:]
    private var artworkPolicy = ArtworkPresentationPolicy(area: .home)

    func updateArtworkPolicy(_ policy: ArtworkPresentationPolicy) {
        guard artworkPolicy != policy else { return }
        artworkPolicy = policy
        cancelLoads()
        warmedLogos.removeAll()
        appliedModel = nil
        generation &+= 1
    }

    func configure(width: CGFloat, height: CGFloat) {
        guard width != configuredWidth || height != configuredHeight else { return }
        configuredWidth = width
        configuredHeight = height
        view?.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view?.setNeedsLayout()
    }

    func prepare(_ neighbours: [HeroForegroundModel]) {
        var keep = Set(neighbours.map(\.itemID))
        if let applied = appliedModel { keep.insert(applied.itemID) }
        prepared = prepared.filter { keep.contains($0.key) }
        warmedLogos = warmedLogos.filter { keep.contains($0.key) }
        for (id, task) in loadTasks where !keep.contains(id) {
            task.cancel()
            loadTasks[id] = nil
        }
        for model in neighbours {
            prepared[model.itemID] = model
            warmLogo(for: model, generation: generation)
        }
    }

    func apply(_ model: HeroForegroundModel, metadataVisible: Bool, backgroundSample: HeroBackgroundSample? = nil) {
        guard let view else { return }
        let unchanged = appliedModel == model && appliedMetadataVisible == metadataVisible
            && appliedLocale == locale && appliedBackgroundSample == backgroundSample
        guard !unchanged else { return }

        let slideChanged = appliedModel?.itemID != model.itemID
        let hit = prepared[model.itemID] == model
        generation &+= 1
        let gen = generation
        appliedModel = model
        appliedLocale = locale
        view.contentLocale = locale
        appliedMetadataVisible = metadataVisible
        appliedBackgroundSample = backgroundSample
        prepared[model.itemID] = model

        HeroForegroundDiagnostics.emit(
            "apply id=\(model.itemID) slideChanged=\(slideChanged) \(hit ? "HIT" : "MISS")"
        )
        HeroForegroundDiagnostics.measure("update") {
            view.apply(
                model,
                logo: warmedLogos[model.itemID]?.matchingBackground(backgroundSample),
                metadataVisible: metadataVisible,
                slideChanged: slideChanged
            )
        }
        if warmedLogos[model.itemID] == nil {
            warmLogo(for: model, generation: gen, assignIfCurrent: true)
        }
    }

    private func warmLogo(for model: HeroForegroundModel, generation gen: Int, assignIfCurrent: Bool = false) {
        guard warmedLogos[model.itemID] == nil, loadTasks[model.itemID] == nil else { return }
        let id = model.itemID
        let primary = model.logoURL
        let references = logoReferences[id]
            ?? primary.map { [.remote($0)] }
            ?? []
        let fallback = logoFallbacks[id]
        guard !references.isEmpty || fallback != nil else { return }
        let policy = artworkPolicy
        loadTasks[id] = Task { [weak self] in
            let logo = await HeroUIKitLogoRenderer.render(
                references: references,
                asyncFallbackURL: fallback,
                priority: .userInitiated,
                prefersOnlineArtwork: policy.prefersOnlineArtwork
            )
            await MainActor.run {
                guard !Task.isCancelled, let self, self.artworkPolicy == policy else { return }
                self.loadTasks[id] = nil
                guard let logo else { return }
                self.warmedLogos[id] = logo
                if assignIfCurrent, self.appliedModel?.itemID == id, gen <= self.generation {
                    self.view?.setLogo(logo.matchingBackground(self.appliedBackgroundSample), for: id)
                }
            }
        }
    }

    func cancelLoads() {
        for task in loadTasks.values { task.cancel() }
        loadTasks.removeAll()
    }
}
#endif
