// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import Foundation

/// Each distinct size costs a separate server transcode and cache entry, even when two layouts
/// differ by only a few points.
public enum ArtworkResolution {
    public static let rungs: [Int] = [128, 192, 256, 384, 512, 768, 1024, 1536, 2048]

    public static func rung(forPixels pixels: Int) -> Int {
        rungs.first { $0 >= pixels } ?? rungs[rungs.count - 1]
    }

    public static func rung(forPoints points: Double, scale: Double) -> Int {
        rung(forPixels: Int((points * max(1, scale)).rounded(.up)))
    }
}

#endif
