#if canImport(SwiftUI)
import SwiftUI
import CoreModels

public extension SubtitleColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
#endif
