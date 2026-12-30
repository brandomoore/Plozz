import Foundation
import CoreModels

public enum SearchPolicy {
    public static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func shouldSearch(_ normalizedQuery: String) -> Bool {
        !normalizedQuery.isEmpty
    }

    public static func isCurrent(requestedQuery: String, liveQuery: String) -> Bool {
        requestedQuery == normalized(liveQuery)
    }
}
