import CoreModels
import Foundation

enum PlayerControlsFormatting {
    static let cornerFull = 400

    static func nearestIndex(_ options: [Int], _ value: Int) -> Int {
        guard !options.isEmpty else { return 0 }
        var best = 0, bestDelta = Int.max
        for (i, option) in options.enumerated() {
            let delta = abs(option - value)
            if delta < bestDelta { bestDelta = delta; best = i }
        }
        return best
    }

    static func hOffsetLabel(_ pct: Int) -> LocalizedStringResource {
        if pct == 0 { return "Centre" }
        return pct > 0 ? "Right \(pct)%" : "Left \(-pct)%"
    }

    static func cornerLabel(_ pts: Int) -> String {
        pts >= cornerFull ? "Full" : "\(pts)"
    }

    static func colorLabel(_ color: SubtitleColor) -> String {
        SubtitleColor.presets.first(where: { $0.color.red == color.red && $0.color.green == color.green && $0.color.blue == color.blue })?.name ?? "Custom"
    }

    static func edgeSummary(_ s: SubtitleStyle) -> String {
        let shadow = s.edge.style != .none
        let outline = s.border.isEnabled
        switch (shadow, outline) {
        case (true, true): return "On"
        case (true, false): return "Shadow"
        case (false, true): return "Outline"
        case (false, false): return "Off"
        }
    }

    static func boxColorLabel(_ color: SubtitleColor) -> String {
        if color.red == 0, color.green == 0, color.blue == 0 { return "Black" }
        if color.red == 1, color.green == 1, color.blue == 1 { return "White" }
        if color.red == 0.15, color.green == 0.15, color.blue == 0.15 { return "Charcoal" }
        return "Custom"
    }
}
