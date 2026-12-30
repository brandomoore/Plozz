#if canImport(SwiftUI)
import SwiftUI

public extension Font {
    static func plozzCode(size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
#endif
