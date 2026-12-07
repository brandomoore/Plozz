#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public struct PersonSearchPortrait: View {
    let person: MediaPerson

    public init(person: MediaPerson) { self.person = person }

    public var body: some View {
        FallbackAsyncImage(urls: [person.imageURL].compactMap { $0 }, variant: .personHeadshot) {
            ZStack {
                Circle().fill(.quaternary)
                Image(systemName: "person.fill").plozzForeground(.secondary)
            }
        }
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
#endif
