#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct ProfileNameLabel: View {
    private let profile: Profile
    private let showsLock: Bool

    public init(profile: Profile, showsLock: Bool? = nil) {
        self.profile = profile
        self.showsLock = showsLock ?? profile.showsPINLock
    }

    public var body: some View {
        HStack(spacing: 6) {
            Text(verbatim: profile.name)
            if showsLock {
                Image(systemName: "lock.fill")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(profile.name)
        .accessibilityValue(showsLock ? Text(ProfileLockCopy.title) : Text(verbatim: ""))
    }
}

public struct ProfilePickerGridLayout {
    public let contentWidth: CGFloat
    public let columnCount: Int
    public let avatarSize: CGFloat
    public let columnSpacing: CGFloat = 24

    public init(width: CGFloat, itemCount: Int, usesAccessibleText: Bool, horizontalInset: CGFloat = 24) {
        contentWidth = max(1, min(640, width - 2 * horizontalInset))
        let capacity = usesAccessibleText ? 1
            : contentWidth >= 520 ? 4
            : contentWidth >= 340 && itemCount > 6 ? 3 : 2
        columnCount = min(max(1, itemCount), capacity)
        let cellWidth = (contentWidth - CGFloat(columnCount - 1) * columnSpacing) / CGFloat(columnCount)
        avatarSize = min(contentWidth >= 520 ? 104 : 96, max(64, cellWidth - 16))
    }
}
#endif
