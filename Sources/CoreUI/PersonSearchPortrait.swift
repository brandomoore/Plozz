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
                Text(verbatim: person.name.split(whereSeparator: \.isWhitespace).prefix(2)
                    .compactMap(\.first).map(String.init).joined().uppercased())
                    .font(.title2.weight(.medium)).plozzForeground(.secondary)
            }
        }
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
#endif
