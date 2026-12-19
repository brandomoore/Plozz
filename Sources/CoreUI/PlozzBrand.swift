#if canImport(SwiftUI)
import CoreNetworking
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public enum PlozzBrand: String, CaseIterable, Identifiable {
    case standard = "Default", mascot = "Mascot", classic = "Classic"
    public var id: Self { self }
    public var title: LocalizedStringResource {
        switch self {
        case .standard: "Default"
        case .mascot: "Plozzy"
        case .classic: "Classic"
        }
    }

    var alternateName: String? { self == .standard ? nil : rawValue }
}

public extension EnvironmentValues {
    @Entry var plozzBrand: PlozzBrand = .standard
}

#if canImport(UIKit)
@MainActor @Observable
public final class PlozzBrandSelection {
    public static let shared = PlozzBrandSelection(
        read: { UIApplication.shared.alternateIconName },
        change: { try await UIApplication.shared.setAlternateIconName($0) }
    )
    public private(set) var current: PlozzBrand
    public private(set) var changing = false
    private let read: () -> String?
    private let change: (String?) async throws -> Void

    init(read: @escaping () -> String?, change: @escaping (String?) async throws -> Void) {
        self.read = read
        self.change = change
        current = read().flatMap(PlozzBrand.init(rawValue:)) ?? .standard
    }

    public func refresh() {
        current = read().flatMap(PlozzBrand.init(rawValue:)) ?? .standard
    }

    public func select(_ brand: PlozzBrand) async throws {
        guard !changing else { return }
        guard read() != brand.alternateName else { refresh(); return }
        changing = true
        defer { changing = false }
        do {
            try await change(brand.alternateName)
        } catch {
            refresh()
            guard read() == brand.alternateName else { throw error }
            // Some OS versions apply the icon before reporting a completion error.
            PlozzLog.app.info("Installed app icon matches the request despite UIKit error (code=\((error as NSError).code))")
            return
        }
        refresh()
        guard read() == brand.alternateName else { throw CocoaError(.featureUnsupported) }
    }
}

private struct BrandScope: ViewModifier {
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.environment(\.plozzBrand, PlozzBrandSelection.shared.current)
            .onChange(of: phase) { _, phase in
                if phase == .active { PlozzBrandSelection.shared.refresh() }
            }
    }
}

public extension View {
    func plozzBrandScope() -> some View { modifier(BrandScope()) }
}
#endif

public struct PlozzBrandArtwork: View {
    public enum Role: String { case neutral = "Neutral", sad = "Sad", wordmark = "Wordmark" }
    let role: Role
    @Environment(\.plozzBrand) private var brand
    @Environment(\.themePalette) private var palette

    public init(_ role: Role) { self.role = role }

    public var body: some View {
        if brand == .classic {
            classicImage.renderingMode(.original).resizable().interpolation(.none).scaledToFit()
        } else {
            brand.modernArtwork(role.rawValue, isLight: palette.isLight)
                .renderingMode(.original).resizable().scaledToFit()
        }
    }

    private var classicImage: Image {
        switch role {
        case .neutral: Image("PlozzLogo")
        case .sad: Image("PlozzLogoSad")
        case .wordmark: Image("PlozzWordmark")
        }
    }
}

package struct PlozzSetupWordmark: View {
    package init() {}

    package var body: some View {
        PlozzBrandArtwork(.wordmark)
            #if os(tvOS)
            .frame(width: 224, height: 112)
            #else
            .frame(height: 38)
            #endif
            .accessibilityLabel(Text(verbatim: "Plozz"))
    }
}

extension PlozzBrand {
    func modernArtwork(_ role: String, isLight: Bool) -> Image {
        let family = role == "Wordmark" ? "" : "Tv"
        return Image("Brand\(family)\(role)\(isLight ? "Cobalt" : "Pastel")", bundle: .module)
    }
}
#endif
