import Foundation
import CoreModels

enum SeekLandingClassifier {
    static func landing(
        forTarget target: TimeInterval,
        in segments: [MediaSegment]
    ) -> SkipSeekLanding? {
        guard let segment = segments.activeSkippable(at: target) else { return nil }
        let offset = target - segment.start
        return SkipSeekLanding(
            segmentID: segment.id,
            isWithinGrace: offset <= MediaSegment.seekGraceWindow
        )
    }
}
