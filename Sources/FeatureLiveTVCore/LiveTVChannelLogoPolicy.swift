import Foundation

extension LiveTVChannel {
    public var displayedLogoURL: URL? { LiveTVChannelLogoService.shared.displayedLogoURL(for: self) }
}
