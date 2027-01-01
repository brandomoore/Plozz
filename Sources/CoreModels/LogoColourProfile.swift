import Foundation

public struct LogoColourProfile: Equatable, Sendable {
    public static let opaqueAlpha = 128
    public static let colourChroma = 40.0
    public static let monochromeShare = 0.05
    public static let samplePixelStride = 4

    public let meanLuminance: Double
    public let colouredShare: Double

    public var isMonochrome: Bool { colouredShare < Self.monochromeShare }

    public init?(straightRGBA bytes: [UInt8]) {
        var luminance = 0.0
        var coloured = 0
        var count = 0
        var index = 0
        let step = Self.samplePixelStride * 4
        while index + 3 < bytes.count {
            if Int(bytes[index + 3]) > Self.opaqueAlpha {
                let red = Double(bytes[index]), green = Double(bytes[index + 1]), blue = Double(bytes[index + 2])
                luminance += 0.2126 * red + 0.7152 * green + 0.0722 * blue
                if max(red, green, blue) - min(red, green, blue) > Self.colourChroma { coloured += 1 }
                count += 1
            }
            index += step
        }
        guard count > 0 else { return nil }
        meanLuminance = luminance / Double(count)
        colouredShare = Double(coloured) / Double(count)
    }
}
