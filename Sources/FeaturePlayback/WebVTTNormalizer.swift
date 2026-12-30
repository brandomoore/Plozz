import Foundation

public enum WebVTTNormalizer {
    public static func normalize(_ text: String) -> String {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let trimmedLeading = unified.drop(while: { $0 == "\u{FEFF}" || $0 == "\n" || $0 == " " })

        if trimmedLeading.hasPrefix("WEBVTT") {
            return unified
        }
        return convertSRT(unified)
    }

    private static func convertSRT(_ srt: String) -> String {
        let converted = srt
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                line.contains("-->") ? rewriteTimingLine(String(line)) : String(line)
            }
            .joined(separator: "\n")
        return "WEBVTT\n\n" + converted
    }

    private static func rewriteTimingLine(_ line: String) -> String {
        var result = ""
        result.reserveCapacity(line.count)
        let chars = Array(line)
        for (i, ch) in chars.enumerated() {
            if ch == "," ,
               i > 0, chars[i - 1].isNumber,
               i + 1 < chars.count, chars[i + 1].isNumber {
                result.append(".")
            } else {
                result.append(ch)
            }
        }
        return result
    }
}
