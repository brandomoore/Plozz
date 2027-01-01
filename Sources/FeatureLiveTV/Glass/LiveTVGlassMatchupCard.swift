#if os(tvOS)
import Foundation

struct LiveTVGlassMatchup: Equatable {
    var leftTeam: String
    var rightTeam: String
    var crests: [URL?]
    var leagueBadgeURL: URL?
    var glyphSymbol: String
    var hasAwayHome: Bool
    var isLive: Bool
    var startText: String?
}

import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVGlassMatchupCard: View {
    let matchup: LiveTVGlassMatchup

    private static let height: CGFloat = 259
    private static let crestSide: CGFloat = 110

    var body: some View {
        ZStack {
            HStack(spacing: 0) {
                half(name: matchup.leftTeam, crest: matchup.crests.first ?? nil, label: matchup.hasAwayHome ? "AWAY" : nil, tint: .left)
                Rectangle().fill(.white.opacity(0.2)).frame(width: 2)
                half(name: matchup.rightTeam, crest: matchup.crests.dropFirst().first ?? nil, label: matchup.hasAwayHome ? "HOME" : nil, tint: .right)
            }
            centre
        }
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 40, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(matchup.leftTeam) versus \(matchup.rightTeam)", comment: "Accessibility label of the sports matchup card. The first and second %@ are team names."))
    }

    private enum Side { case left, right }

    private func half(name: String, crest: URL?, label: LocalizedStringKey?, tint: Side) -> some View {
        VStack(spacing: 6) {
            if let crest {
                ChannelLogoArtwork(
                    name: "", logoURL: crest, size: CGSize(width: Self.crestSide, height: Self.crestSide), cornerRadius: 0,
                    artworkInset: 0, style: .bare()
                )
                .frame(width: Self.crestSide, height: Self.crestSide)
            }
            Text(name)
                .font(PlozzTypography.font(size: 30, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .multilineTextAlignment(.center)
            if let label {
                Text(label)
                    .font(PlozzTypography.font(size: 18, weight: .semibold))
                    .tracking(3)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 12)
        .background(tint == .left ? Color(red: 0.12, green: 0.22, blue: 0.45) : Color(red: 0.08, green: 0.28, blue: 0.38))
    }

    private var centre: some View {
        VStack(spacing: 6) {
            if let badge = matchup.leagueBadgeURL {
                ChannelLogoArtwork(name: "", logoURL: badge, size: CGSize(width: 56, height: 40), cornerRadius: 0, artworkInset: 0, style: .bare())
                    .frame(width: 56, height: 40)
            } else {
                Image(systemName: matchup.glyphSymbol).font(PlozzTypography.font(size: 32, weight: .semibold))
            }
            if matchup.isLive {
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 12, height: 12)
                    Text(LocalizedStringResource("liveTV.matchup.liveBadge", defaultValue: "LIVE", comment: "Badge on the sports matchup card while the event is on.")).font(PlozzTypography.font(size: 18, weight: .heavy)).tracking(2)
                }
            } else if let start = matchup.startText {
                Text(start).font(PlozzTypography.font(size: 20, weight: .semibold))
            }
            Text("VS", comment: "Between the two team names on the sports matchup card.")
                .font(PlozzTypography.font(size: 22, weight: .heavy))
                .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
#endif
