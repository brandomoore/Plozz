#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public enum MediaLibraryMark: Equatable, Sendable {
    case notInLibrary
    case requestable
    case requested

    public var systemImage: String {  // l10n:content — SF Symbol name, not copy
        switch self {
        case .notInLibrary: return "binoculars.fill"
        case .requestable: return "plus.circle.fill"
        case .requested: return "clock"
        }
    }

    public var accessibilityLabel: LocalizedStringResource {
        switch self {
        case .notInLibrary:
            return LocalizedStringResource(
                "libraryMark.notInLibrary",
                defaultValue: "Not in your library",
                comment: """
                    Accessibility label for the corner mark on a poster whose title \
                    the viewer does not own. Describes a state, not a command.
                    """
            )
        case .requestable:
            return LocalizedStringResource(
                "libraryMark.requestable",
                defaultValue: "Not in your library — can be requested",
                comment: """
                    Accessibility label for the corner mark on a poster whose title \
                    the viewer does not own but can request through Seerr. Describes \
                    a state; selecting the card opens the title, it does not request it.
                    """
            )
        case .requested:
            return LocalizedStringResource(
                "libraryMark.requested",
                defaultValue: "Not in your library — already requested",
                comment: """
                    Accessibility label for the clock on a poster with an existing \
                    pending or approved Seerr request. It does not mean the title \
                    is playable or that a download has started.
                    """
            )
        }
    }

    public static func mark(for item: MediaItem, seerConnected: Bool) -> MediaLibraryMark? {
        mark(
            isNotInLibrary: TitleClassifier.isNotOwnedForBadge(item),
            availability: item.availability,
            seerConnected: seerConnected
        )
    }

    static func mark(
        isNotInLibrary: Bool,
        availability: MediaAvailabilityStatus?,
        seerConnected: Bool
    ) -> MediaLibraryMark? {
        guard isNotInLibrary else { return nil }
        guard seerConnected else { return .notInLibrary }
        switch availability {
        case .pending, .processing: return .requested
        default: return .requestable
        }
    }
}

public struct MediaLibraryMarkView: View {
    private let mark: MediaLibraryMark
    private let size: CGFloat

    private static let secondaryLayer = Color(white: 0.5).opacity(0.7)

    public init(mark: MediaLibraryMark, size: CGFloat) {
        self.mark = mark
        self.size = size
    }

    public var body: some View {
        let symbol = Image(systemName: mark.systemImage).resizable().scaledToFit()
        Group {
            if mark == .requested || mark == .requestable {
                Circle().fill(Self.secondaryLayer)
                    .overlay {
                        if mark == .requested {
                            symbol.symbolRenderingMode(.monochrome)
                                .foregroundStyle(.white)
                                .mask { Circle().scaleEffect(0.72) }
                        } else {
                            symbol.symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .clear)
                        }
                    }
            } else {
                symbol.symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Self.secondaryLayer)
            }
        }
        .frame(width: size, height: size)
        .font(.system(size: size, weight: .semibold))
        .accessibilityLabel(Text(mark.accessibilityLabel))
    }

    public static func size(forCardWidth width: CGFloat) -> CGFloat {
        (width * (MediaWatchIndicatorStyle.badgeSize / MediaWatchIndicatorStyle.posterWidth)).rounded()
    }
}
#endif
