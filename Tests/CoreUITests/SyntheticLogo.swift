#if canImport(UIKit)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A channel logo drawn for the tests: invented words in block letters and plain shapes, so the tests need no image files. Every mark
/// fills its integer rectangle to all four edges, so where the ink is (`inkRect`) and its shape follow from the drawing alone.
struct SyntheticLogo {
    struct Colour: Equatable {
        let r: UInt8, g: UInt8, b: UInt8
        init(_ r: UInt8, _ g: UInt8, _ b: UInt8) { self.r = r; self.g = g; self.b = b }

        static let black = Colour(8, 8, 10)
        static let white = Colour(255, 255, 255)
        static let navy = Colour(12, 24, 84)
        static let red = Colour(230, 30, 40)
        static let blue = Colour(0, 120, 215)
        /// Too bright to count as dark ink, too dark to read on the dark row.
        static let midBlue = Colour(0, 80, 160)
        static let green = Colour(0, 140, 70)
        static let orange = Colour(240, 130, 30)
    }

    enum Shape {
        case box, disc
        /// Block letters; only the letters of `glyphs`.
        case word(String)
    }

    struct Mark {
        let shape: Shape, colour: Colour, x: Int, y: Int, width: Int, height: Int
        init(_ shape: Shape, _ colour: Colour, x: Int, y: Int, width: Int, height: Int) {
            self.shape = shape; self.colour = colour; self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    let name: String, width: Int, height: Int
    /// The flat colour behind the marks; nil draws them on transparency.
    var background: Colour?
    let marks: [Mark]

    /// The marks' bounding box, origin at the top left.
    var inkRect: CGRect {
        marks.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }.reduce(.null) { $0.union($1) }
    }

    // MARK: Files

    var png: Data { encoded(.png, quality: nil) }
    /// A JPEG has no transparency: the logo needs a `background`.
    var jpeg: Data { precondition(background != nil); return encoded(.jpeg, quality: 0.92) }

    var image: CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        if let background { fill(context, background, CGRect(x: 0, y: 0, width: width, height: height)) }
        for mark in marks { draw(mark, in: context) }
        return context.makeImage()!
    }

    private func encoded(_ type: UTType, quality: Double?) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        CGImageDestinationAddImage(destination, image, options)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    // MARK: Drawing

    private func fill(_ context: CGContext, _ colour: Colour, _ rect: CGRect) {
        set(colour, in: context)
        context.fill(rect)
    }

    private func set(_ colour: Colour, in context: CGContext) {
        context.setFillColor(red: CGFloat(colour.r) / 255, green: CGFloat(colour.g) / 255, blue: CGFloat(colour.b) / 255, alpha: 1)
    }

    private func draw(_ mark: Mark, in context: CGContext) {
        let rect = CGRect(x: mark.x, y: mark.y, width: mark.width, height: mark.height)
        switch mark.shape {
        case .box: fill(context, mark.colour, rect)
        case .disc: set(mark.colour, in: context); context.fillEllipse(in: rect)
        case .word(let word):
            // Five columns a letter and one between letters; every cell edge is rounded to a pixel, so the letters have hard edges.
            let columns = word.count * 6 - 1
            func left(_ column: Int) -> Int { mark.x + mark.width * column / columns }
            func top(_ row: Int) -> Int { mark.y + mark.height * row / 5 }
            for (index, letter) in word.enumerated() {
                for (row, cells) in Self.glyphs[letter]!.enumerated() {
                    for (column, cell) in cells.enumerated() where cell == "#" {
                        let x = left(index * 6 + column), y = top(row)
                        fill(context, mark.colour, CGRect(x: x, y: y, width: left(index * 6 + column + 1) - x, height: top(row + 1) - y))
                    }
                }
            }
        }
    }

    private static let glyphs: [Character: [String]] = [
        "A": ["#####", "#...#", "#####", "#...#", "#...#"], "E": ["#####", "#....", "####.", "#....", "#####"],
        "K": ["#...#", "#..#.", "###..", "#..#.", "#...#"], "L": ["#....", "#....", "#....", "#....", "#####"],
        "N": ["#...#", "##..#", "#.#.#", "#..##", "#...#"], "O": ["#####", "#...#", "#...#", "#...#", "#####"],
        "R": ["#####", "#...#", "#####", "#..#.", "#...#"], "T": ["#####", "..#..", "..#..", "..#..", "..#.."],
        "U": ["#...#", "#...#", "#...#", "#...#", "#####"], "V": ["#...#", "#...#", "#...#", ".#.#.", "..#.."],
        "Z": ["#####", "...#.", "..#..", ".#...", "#####"]
    ]
}

// MARK: The logos the tests share

extension SyntheticLogo {
    /// Black wordmark and a red mark on transparency, wide.
    static let darkWordmark = SyntheticLogo(name: "dark wordmark", width: 960, height: 244, marks: [
        Mark(.disc, .red, x: 0, y: 0, width: 244, height: 244), Mark(.word("ZUNO"), .black, x: 280, y: 30, width: 680, height: 184)
    ])
    /// The same idea with a small mark at the right.
    static let darkWordmarkSmallMark = SyntheticLogo(name: "dark wordmark, small mark", width: 960, height: 364, marks: [
        Mark(.word("VELTRA"), .black, x: 0, y: 80, width: 760, height: 284), Mark(.disc, .red, x: 784, y: 0, width: 176, height: 176)
    ])
    /// The same idea with a second, thin line of text.
    static let darkWordmarkThinLine = SyntheticLogo(name: "dark wordmark, thin line", width: 960, height: 539, marks: [
        Mark(.disc, .red, x: 0, y: 0, width: 240, height: 240), Mark(.word("VELTRA"), .black, x: 0, y: 260, width: 960, height: 220),
        Mark(.word("NEKTOLORAZ"), .black, x: 0, y: 509, width: 700, height: 30)
    ])
    /// All dark text and one small red dot.
    static let nearlyAllDark = SyntheticLogo(name: "nearly all dark", width: 2_000, height: 498, marks: [
        Mark(.word("ZUNOVELTRA"), .black, x: 0, y: 0, width: 1_800, height: 498), Mark(.disc, .red, x: 1_840, y: 338, width: 160, height: 160)
    ])
    /// Three colour marks, two with a white letter, over a navy wordmark in two lines. The marks lie in the top third, right of 40%.
    static func marksOverNavyWordmark(scale: Int = 1) -> SyntheticLogo {
        func mark(_ shape: Shape, _ colour: Colour, _ x: Int, _ y: Int, _ width: Int, _ height: Int) -> Mark {
            Mark(shape, colour, x: x * scale, y: y * scale, width: width * scale, height: height * scale)
        }
        return SyntheticLogo(name: "marks over a navy wordmark", width: 314 * scale, height: 204 * scale, marks: [
            mark(.disc, .red, 132, 0, 60, 60), mark(.word("Z"), .white, 150, 20, 24, 20),
            mark(.box, .blue, 194, 0, 58, 60), mark(.word("T"), .white, 210, 18, 26, 24),
            mark(.box, .green, 254, 0, 60, 60),
            mark(.word("VELTRA"), .navy, 0, 76, 314, 60), mark(.word("ZUNORA"), .navy, 0, 146, 314, 58)
        ])
    }
    /// Very wide, in a blue that is not dark ink but does not read on the dark row.
    static let wideMidBlue = SyntheticLogo(name: "wide mid blue", width: 2_000, height: 296, marks: [
        Mark(.word("VELTRAZUNO"), .midBlue, x: 0, y: 0, width: 1_700, height: 296), Mark(.disc, .red, x: 1_704, y: 0, width: 296, height: 296)
    ])
    /// Large, on a white box: strips cleanly, but arrives fully opaque.
    static let largeBoxed = SyntheticLogo(name: "large boxed", width: 1_000, height: 944, background: .white, marks: [
        Mark(.box, .red, x: 120, y: 120, width: 760, height: 330), Mark(.word("ZUNO"), .navy, x: 120, y: 520, width: 760, height: 300)
    ])

    /// 96 × 96 opaque tiles, the usual shape of a playlist's logo.
    static let tiles: [SyntheticLogo] = [
        tile("wide dark wordmark on white", .white, [Mark(.word("ZUNO"), .black, x: 8, y: 34, width: 80, height: 28)]),
        tile("mark over wordmark on white", .white, [
            Mark(.disc, .red, x: 30, y: 12, width: 36, height: 36), Mark(.word("VELT"), .black, x: 14, y: 58, width: 68, height: 24)]),
        tile("tall mark on white", .white, [Mark(.disc, .orange, x: 36, y: 6, width: 26, height: 84)]),
        tile("square colour mark on white", .white, [Mark(.disc, .red, x: 16, y: 16, width: 64, height: 64)]),
        tile("two colour wordmark on white", .white, [
            Mark(.word("ZU"), .blue, x: 8, y: 30, width: 38, height: 36), Mark(.word("NO"), .red, x: 52, y: 30, width: 36, height: 36)]),
        tile("low wide wordmark on white", .white, [Mark(.word("VELT"), .green, x: 6, y: 40, width: 84, height: 20)]),
        tile("red mark and white wordmark on black", .black, [
            Mark(.disc, .red, x: 6, y: 22, width: 52, height: 52), Mark(.word("ZU"), .white, x: 62, y: 38, width: 28, height: 20)]),
        tile("wordmark touching both sides", .white, [Mark(.word("ZUNO"), .red, x: 0, y: 32, width: 96, height: 30)])
    ]

    private static func tile(_ name: String, _ background: Colour, _ marks: [Mark]) -> SyntheticLogo {
        SyntheticLogo(name: name, width: 96, height: 96, background: background, marks: marks)
    }
}
#endif
