import AVFoundation
import CoreModels

actor SubtitleSampleCanvas {
    enum Failure: Error {
        case allocation, busy, drawing, format, sample
    }

    private var pool: CVPixelBufferPool?
    private var dimensions = CGSize.zero
    private let previousInk = "PlozzSubtitleInk" as CFString

    func makeSample(images: [SubtitleImage], rects: [CGRect], size: CGSize, scale: CGFloat,
                    time: Double) throws -> sending CMSampleBuffer {
        try Task.checkCancellation()
        guard size.width.isFinite, size.height.isFinite, scale.isFinite, scale > 0,
              size.width > 0, size.height > 0, size.width * scale <= 4096, size.height * scale <= 4096,
              images.count == rects.count, time.isFinite else { throw Failure.drawing }
        let width = Int((size.width * scale).rounded())
        let height = Int((size.height * scale).rounded())
        let pixels = CGSize(width: width, height: height)
        guard width > 0, height > 0, width * height <= 3840 * 2160 else { throw Failure.drawing }
        if dimensions != pixels {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess else {
                throw Failure.allocation
            }
            dimensions = pixels
        }
        var pixelBuffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
        guard let pool else { throw Failure.allocation }
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixelBuffer)
        if status == kCVReturnWouldExceedAllocationThreshold { throw Failure.busy }
        guard status == kCVReturnSuccess, let pixelBuffer else { throw Failure.allocation }
        try draw(images, in: rects, size: size, buffer: pixelBuffer)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                           formatDescriptionOut: &format) == noErr,
              let format else { throw Failure.format }
        var sample: CMSampleBuffer?
        // Common multiple of the 90 kHz media clock and 23.976, 29.97 and 59.94 fps grids.
        let ticks = (time * 360_000).rounded()
        guard let value = Int64(exactly: ticks) else { throw Failure.sample }
        let pts = CMTime(value: value, timescale: 360_000)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
            formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr,
            let sample else { throw Failure.sample }
        return sample
    }

    private func draw(_ images: [SubtitleImage], in rects: [CGRect], size: CGSize, buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Failure.drawing }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard let address = CVPixelBufferGetBaseAddress(buffer),
              let context = CGContext(data: address, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                        | CGImageAlphaInfo.premultipliedFirst.rawValue) else { throw Failure.drawing }
        if let prior = CVBufferCopyAttachment(buffer, previousInk, nil) as? [NSValue] {
            for rect in prior { context.clear(rect.cgRectValue) }
        } else {
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let scaleX = CGFloat(width) / size.width
        let scaleY = CGFloat(height) / size.height
        var ink: [NSValue] = []
        for (image, rect) in zip(images, rects) {
            var target = CGRect(x: rect.minX * scaleX, y: (size.height - rect.maxY) * scaleY,
                                width: rect.width * scaleX, height: rect.height * scaleY)
            let native = CGSize(width: image.cgImage.width, height: image.cgImage.height)
            if target.width.rounded() == native.width, target.height.rounded() == native.height {
                target = CGRect(x: target.minX.rounded(), y: target.minY.rounded(),
                                width: native.width, height: native.height)
            }
            context.draw(image.cgImage, in: target)
            ink.append(NSValue(cgRect: target.integral))
        }
        CVBufferSetAttachment(buffer, previousInk, ink as CFArray, .shouldNotPropagate)
    }
}
