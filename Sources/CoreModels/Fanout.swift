import Foundation

public enum FanoutPublication: Sendable, Equatable {
    case completeOnly
    case progressive
}

public struct FanoutResult<Value: Sendable>: Sendable {
    public var value: Value
    public var failures: [String: AppError]
    public var pending: Set<String>

    public var isComplete: Bool { pending.isEmpty }

    public init(value: Value, failures: [String: AppError], pending: Set<String>) {
        self.value = value
        self.failures = failures
        self.pending = pending
    }
}

public enum Fanout {
    public static func run<Element: Sendable, Value: Sendable>(
        sources: [String],
        publication: FanoutPublication = .progressive,
        fetch: @escaping @Sendable (String) async -> Result<Element, AppError>,
        merge: @Sendable ([Element]) -> Value,
        onProgress: @Sendable (FanoutResult<Value>) async -> Void
    ) async -> FanoutResult<Value> {
        var uniqueSources: [String] = []
        for source in sources where !uniqueSources.contains(source) {
            uniqueSources.append(source)
        }

        if uniqueSources.count <= 1 {
            guard let source = uniqueSources.first else {
                let empty = FanoutResult(value: merge([]), failures: [:], pending: [])
                await onProgress(empty)
                return empty
            }
            var failures: [String: AppError] = [:]
            var elements: [Element] = []
            switch await fetch(source) {
            case let .success(element): elements.append(element)
            case let .failure(error): failures[source] = error
            }
            let result = FanoutResult(value: merge(elements), failures: failures, pending: [])
            await onProgress(result)
            return result
        }

        var values: [String: Element] = [:]
        var failures: [String: AppError] = [:]
        var pending = Set(uniqueSources)
        var published = false

        await withTaskGroup(of: (String, Result<Element, AppError>).self) { group in
            for source in uniqueSources {
                group.addTask { (source, await fetch(source)) }
            }
            for await (source, outcome) in group {
                pending.remove(source)
                switch outcome {
                case let .success(element):
                    values[source] = element
                case let .failure(error):
                    failures[source] = error
                }
                let snapshot = FanoutResult(
                    value: merge(uniqueSources.compactMap { values[$0] }),
                    failures: failures,
                    pending: pending
                )
                if publication == .progressive || snapshot.isComplete {
                    published = true
                    await onProgress(snapshot)
                }
            }
        }

        let final = FanoutResult(
            value: merge(uniqueSources.compactMap { values[$0] }),
            failures: failures,
            pending: []
        )
        if !published {
            await onProgress(final)
        }
        return final
    }
}
