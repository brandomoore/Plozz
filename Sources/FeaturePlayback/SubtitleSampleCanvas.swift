import AVFoundation
import CoreModels
import IOSurface

actor SubtitleSampleCanvas {
    enum Failure: Error {
        case allocation, busy, drawing, format, sample
    }

    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    private var dimensions = CGSize.zero
    private let inkBySurface = NSMapTable<IOSurfaceRef, NSArray>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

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
            format = nil
        }
        var pixelBuffer: CVPixelBuffer?
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
        guard let pool else { throw Failure.allocation }
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixelBuffer)
        if status == kCVReturnWouldExceedAllocationThreshold { throw Failure.busy }
        guard status == kCVReturnSuccess, let pixelBuffer else { throw Failure.allocation }
        try draw(images, in: rects, size: size, buffer: pixelBuffer)
        if format == nil {
            guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer,
                                                               formatDescriptionOut: &format) == noErr else {
                throw Failure.format
            }
        }
        guard let format else { throw Failure.format }
        return try Self.timedSample(pixelBuffer, format: format, time: time)
    }

    static func timedSample(_ pixelBuffer: CVPixelBuffer, format: CMVideoFormatDescription,
                            time: Double) throws -> CMSampleBuffer {
        var sample: CMSampleBuffer?
        // Common multiple of 90 kHz and half-frame steps through 59.94 fps, including 47.952.
        let timescale: CMTimeScale = 1_440_000
        let ticks = (time * Double(timescale)).rounded()
        guard let value = Int64(exactly: ticks) else { throw Failure.sample }
        let pts = CMTime(value: value, timescale: timescale)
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
        let scaleX = CGFloat(width) / size.width
        let scaleY = CGFloat(height) / size.height
        let targets = zip(images, rects).map { image, rect in
            var target = CGRect(x: rect.minX * scaleX, y: (size.height - rect.maxY) * scaleY,
                                width: rect.width * scaleX, height: rect.height * scaleY)
            let native = CGSize(width: image.cgImage.width, height: image.cgImage.height)
            if target.width.rounded() == native.width, target.height.rounded() == native.height {
                target = CGRect(x: target.minX.rounded(), y: target.minY.rounded(),
                                width: native.width, height: native.height)
            }
            return target
        }
        let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
        let overwrite = targets.first.flatMap { $0 == $0.integral ? $0 : nil } ?? .null
        if let surface, let prior = inkBySurface.object(forKey: surface) as? [NSValue] {
            for value in prior {
                let rect = value.cgRectValue
                let overlap = rect.intersection(overwrite)
                guard !overlap.isNull, overlap.height == rect.height else { context.clear(rect); continue }
                if rect.minX < overlap.minX {
                    context.clear(rect.divided(atDistance: overlap.minX - rect.minX, from: .minXEdge).slice)
                }
                if rect.maxX > overlap.maxX {
                    context.clear(rect.divided(atDistance: rect.maxX - overlap.maxX, from: .maxXEdge).slice)
                }
            }
        } else {
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if !overwrite.isNull { context.setBlendMode(.copy) }
        for (index, image) in images.enumerated() {
            if index == 1 { context.setBlendMode(.normal) }
            context.draw(image.cgImage, in: targets[index])
        }
        if let surface {
            inkBySurface.setObject(targets.map { NSValue(cgRect: $0.integral) } as NSArray, forKey: surface)
        }
    }
}
