#if canImport(SwiftUI)
import SwiftUI

public struct PersonalRatingMenu {
    public let rating: Double?
    public let running: Bool
    public let failure: LocalizedStringResource?
    public let setRating: (Double?) -> Void
    public let retry: () -> Void
    public let watchlisted: Bool?
    public let toggleWatchlist: () -> Void

    public init(
        rating: Double?, running: Bool, failure: LocalizedStringResource?,
        setRating: @escaping (Double?) -> Void, retry: @escaping () -> Void,
        watchlisted: Bool? = nil, toggleWatchlist: @escaping () -> Void = {}
    ) {
        self.rating = rating
        self.running = running
        self.failure = failure
        self.setRating = setRating
        self.retry = retry
        self.watchlisted = watchlisted
        self.toggleWatchlist = toggleWatchlist
    }

    public func score(_ value: Double) -> Text {
        Text(value, format: .number) + Text(verbatim: " / 10")
    }
}

#if os(macOS)
extension PersonalRatingMenu: View {
    public var body: some View {
        Menu {
            if let failure {
                Text(failure)
                Button("Refresh", action: retry)
            } else {
                Section("Your rating") {
                    ForEach(2...20, id: \.self) { step in
                        let value = Double(step) / 2
                        Button { setRating(value) } label: {
                            if rating == value {
                                Label { score(value) } icon: { Image(systemName: "checkmark") }
                            } else {
                                score(value)
                            }
                        }
                        .disabled(rating == value)
                    }
                    if rating != nil {
                        Button("Remove rating", role: .destructive) { setRating(nil) }
                    }
                }
                if let watchlisted {
                    Button(watchlisted ? "Remove from MDBList watchlist" : "Add to MDBList watchlist",
                           action: toggleWatchlist)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: failure != nil ? "exclamationmark.circle" : rating == nil ? "star" : "star.fill")
                if let rating {
                    Text(rating, format: .number)
                } else {
                    Text("Rate")
                }
            }
            .monospacedDigit()
            .fixedSize()
        }
        .menuIndicator(.hidden)
        .disabled(running)
        .accessibilityLabel("Your rating")
        .accessibilityValue(failure.map(Text.init) ?? rating.map(score) ?? Text("Not rated"))
        .accessibilityIdentifier("detail-personal-rating")
    }
}
#endif
#endif
