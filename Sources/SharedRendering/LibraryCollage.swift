#if canImport(CoreGraphics)
import CoreGraphics
import Foundation

package enum LibraryCollage {
    package static let size = CGSize(width: 720, height: 405)

    /// The caller provides a top-left origin and draws each poster in its native orientation.
    package static func draw<Image>(
        _ images: [Image], in context: CGContext, dimensions: (Image) -> CGSize, paint: (Image, CGRect) -> Void
    ) {
        context.setFillColor(red: 0.08, green: 0.10, blue: 0.15, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        guard !images.isEmpty else { return }
        context.saveGState()
        context.translateBy(x: -75, y: -170)
        context.rotate(by: -.pi / 24)
        let width: CGFloat = 222
        let height = width * 1.5
        for row in 0..<3 {
            for column in 0..<5 {
                let image = images[(row * 5 + column) % images.count]
                let source = dimensions(image)
                guard source.width > 0, source.height > 0 else { continue }
                let rect = CGRect(
                    x: CGFloat(column) * (width + 6),
                    y: CGFloat(row) * (height + 6) + (column.isMultiple(of: 2) ? 0 : -65),
                    width: width, height: height
                )
                context.saveGState()
                context.clip(to: rect)
                let scale = max(rect.width / source.width, rect.height / source.height)
                paint(image, CGRect(
                    x: rect.midX - source.width * scale / 2,
                    y: rect.midY - source.height * scale / 2,
                    width: source.width * scale, height: source.height * scale
                ))
                context.restoreGState()
            }
        }
        context.restoreGState()
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [0.12, 0.25, 0.70].map { CGColor(gray: 0, alpha: $0) } as CFArray,
            locations: [0, 0.45, 1]
        ) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }
}
#endif
