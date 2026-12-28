import struct AetherEngine.SubtitleCue
import CoreModels
import Foundation

extension CoreModels.SubtitleCue {
    package init(decoding cue: AetherEngine.SubtitleCue) {
        let body: Body
        switch cue.body {
        case .image(let image):
            body = .image(.init(cgImage: image.cgImage, normalizedRect: image.position, canvasSize: image.canvasSize))
        case .text(let string):
            body = .text(.init(string, layout: cue.captionLayout))
        case .richText(let runs):
            let visible = runs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            body = .text(.init(runs: runs.map { run in
                .init(run.text, color: run.color.map {
                    .init(red: Double($0.r) / 255, green: Double($0.g) / 255, blue: Double($0.b) / 255)
                })
            }, isItalic: !visible.isEmpty && visible.allSatisfy(\.isItalic),
               isBold: !visible.isEmpty && visible.allSatisfy(\.isBold), layout: cue.captionLayout))
        }
        self.init(id: cue.id, start: cue.startTime, end: cue.endTime, body: body)
    }
}

private extension AetherEngine.SubtitleCue {
    var captionLayout: SubtitleCueLayout? {
        guard let placement, placement.alignment != nil || placement.position != nil else { return nil }
        return .init(alignment: placement.alignment.flatMap(SubtitleAlignment.init(rawValue:)) ?? .bottomCenter,
                     anchor: placement.position)
    }
}
