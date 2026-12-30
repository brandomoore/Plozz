#if canImport(SwiftUI)
import SwiftUI

public struct InlineErrorMessage: View {
    @Environment(\.themePalette) private var palette

    private let message: Text
    private let systemImage: String

    public init(
        _ message: Text,
        systemImage: String = "exclamationmark.triangle.fill"
    ) {
        self.message = message
        self.systemImage = systemImage
    }

    public var body: some View {
        Label {
            message
        } icon: {
            Image(systemName: systemImage)
        }
        .foregroundStyle(palette.errorText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
