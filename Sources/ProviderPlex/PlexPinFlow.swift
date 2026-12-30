import Foundation

public enum PlexPinFlow {
    public enum Outcome: Equatable, Sendable {
        case pending
        case claimed(authToken: String)
    }

    static func evaluate(pin: PlexPinDTO) -> Outcome {
        guard let token = pin.authToken,
              !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .pending
        }
        return .claimed(authToken: token)
    }
}
