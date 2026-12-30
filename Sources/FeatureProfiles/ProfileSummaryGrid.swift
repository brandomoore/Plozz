#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct ProfileSummaryGrid: View {
    private let profiles: [Profile]
    private let avatarSize: CGFloat
    private let itemWidth: CGFloat
    private let spacing: CGFloat
    private let nameFont: Font
    private let nameLineLimit: Int?
    private let focusableProfiles: Bool

    public init(
        profiles: [Profile],
        avatarSize: CGFloat,
        itemWidth: CGFloat,
        spacing: CGFloat,
        nameFont: Font,
        nameLineLimit: Int? = 1,
        focusableProfiles: Bool = false
    ) {
        self.profiles = profiles
        self.avatarSize = avatarSize
        self.itemWidth = itemWidth
        self.spacing = spacing
        self.nameFont = nameFont
        self.nameLineLimit = nameLineLimit
        self.focusableProfiles = focusableProfiles
    }

    public var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: itemWidth, maximum: itemWidth), spacing: spacing)],
            alignment: .leading,
            spacing: spacing
        ) {
            ForEach(profiles, id: \.id) { profile in
                VStack(spacing: avatarSize * 0.11) {
                    ProfileAvatarView(profile: profile, size: avatarSize)
                    ProfileNameLabel(profile: profile)
                        .font(nameFont)
                        .lineLimit(nameLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .minimumScaleFactor(0.8)
                }
                .frame(width: itemWidth)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("setup-summary-profile-\(profile.id)")
                #if os(tvOS)
                .focusable(focusableProfiles)
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
