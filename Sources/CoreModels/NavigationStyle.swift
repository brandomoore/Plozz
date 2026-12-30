import Foundation

public enum NavigationStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case rail
    case sidebar
    case tabBar

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .tabBar:
            return LocalizedStringResource(
                "navigationStyle.tabBar",
                defaultValue: "Top Bar",
                comment: "Navigation layout option in Settings > Appearance."
            )
        case .sidebar:
            return LocalizedStringResource(
                "navigationStyle.sidebar",
                defaultValue: "Sidebar",
                comment: "Navigation layout option in Settings > Appearance."
            )
        case .rail:
            return LocalizedStringResource(
                "navigationStyle.rail",
                defaultValue: "Pinned Sidebar",
                comment: "Navigation layout option in Settings > Appearance."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .tabBar: return "rectangle.topthird.inset.filled"
        case .sidebar: return "sidebar.left"
        case .rail: return "sidebar.leading"
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .tabBar:
            return LocalizedStringResource(
                "navigationStyle.detail.horizontal",
                defaultValue: "Navigation scrolls across the top.",
                comment: "One-line explanation shown under the navigation-style picker."
            )
        case .sidebar:
            return LocalizedStringResource(
                "navigationStyle.detail.sidebar",
                defaultValue: "The native sidebar opens from the top left.",
                comment: "One-line explanation shown under the navigation-style picker."
            )
        case .rail:
            return LocalizedStringResource(
                "navigationStyle.detail.rail",
                defaultValue: "The pinned sidebar stays visible on the left.",
                comment: "One-line explanation shown under the navigation-style picker."
            )
        }
    }

    public var hasLeadingEdgeChrome: Bool {
        switch self {
        case .sidebar, .rail: return true
        case .tabBar: return false
        }
    }

    public static let `default`: NavigationStyle = .rail

    public static let storageKey = "navigationStyle"
}
