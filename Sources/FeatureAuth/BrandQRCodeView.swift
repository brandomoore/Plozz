#if canImport(SwiftUI) && canImport(UIKit)
import CoreUI
import SwiftUI
import UIKit

public enum PlexBrand {
    public static let gold = Color(red: 0xE5 / 255, green: 0xA0 / 255, blue: 0x0D / 255)
}

public struct BrandQRCodeView: View {
    @Environment(\.themePalette) private var palette

    let payload: String
    var moduleColor: Color?
    var size: CGFloat

    public init(
        payload: String,
        moduleColor: Color? = nil,
        size: CGFloat = 440
    ) {
        self.payload = payload
        self.moduleColor = moduleColor
        self.size = size
    }

    public var body: some View {
        let tint = moduleColor ?? palette.primaryText
        QRCodeView(payload, transparentBackground: true)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
    }
}

#endif
