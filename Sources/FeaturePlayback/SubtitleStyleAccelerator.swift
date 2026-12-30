import Foundation

struct SubtitleStyleAccelerator {
    static let holdWindow: TimeInterval = 0.32

    private var slot: Int?
    private var sign: Int = 0
    private var lastMove: Date = .distantPast
    private var streak: Int = 0

    init() {}

    mutating func magnitude(slot: Int, sign: Int, now: Date = Date()) -> Int {
        let held = self.slot == slot
            && self.sign == sign
            && now.timeIntervalSince(lastMove) < Self.holdWindow
        let newStreak = held ? streak + 1 : 0
        self.slot = slot
        self.sign = sign
        lastMove = now
        streak = newStreak
        return Self.rampMagnitude(newStreak)
    }

    static func rampMagnitude(_ streak: Int) -> Int {
        switch streak {
        case ..<3: return 1
        case ..<8: return 2
        case ..<16: return 4
        default: return 8
        }
    }
}
