import Foundation

@MainActor
public enum Appreciation {
    private static let key = "appreciation.successfulSessions"

    public static func completedSession(defaults: UserDefaults = .standard) {
        let count = defaults.integer(forKey: key)
        if count < 3 { defaults.set(count + 1, forKey: key) }
    }

    public static func consume(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.integer(forKey: key) == 3 else { return false }
        defaults.set(4, forKey: key)
        return true
    }
}
