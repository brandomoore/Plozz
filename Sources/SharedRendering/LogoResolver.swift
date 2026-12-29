import CoreModels
import Foundation

/// Both adapters return their native, cache-backed logo only after preparing its ink.
package enum LogoResolver {
    package enum Attempt<Logo: Sendable>: Sendable {
        case ready(Logo)
        case unavailable
        case stop
    }

    package struct Selection<Logo: Sendable>: Sendable {
        package let reference: ArtworkReference
        package let logo: Logo
    }

    package static func resolve<Logo: Sendable>(
        library: [ArtworkReference],
        prefersOnline: Bool,
        online: (@Sendable () async -> URL?)?,
        prepare: @escaping @Sendable (ArtworkReference) async -> Attempt<Logo>
    ) async -> Selection<Logo>? {
        var attempted = Set<ArtworkReference>()
        for useOnline in [prefersOnline, !prefersOnline] {
            guard !Task.isCancelled else { return nil }
            let candidates: [ArtworkReference]
            if useOnline {
                guard let online, let url = await FirstPaintWait.value(online), !Task.isCancelled else { continue }
                candidates = [.remote(url)]
            } else {
                candidates = library
            }

            for reference in candidates where attempted.insert(reference).inserted {
                guard !Task.isCancelled else { return nil }
                switch await prepare(reference) {
                case .ready(let logo):
                    return Task.isCancelled ? nil : Selection(reference: reference, logo: logo)
                case .unavailable: continue
                case .stop: return nil
                }
            }
        }
        return nil
    }
}

/// A disappearing view must not wait for a provider that ignores cancellation.
package enum FirstPaintWait {
    package static func value<Value: Sendable>(
        _ operation: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let (stream, continuation) = AsyncStream<Value>.makeStream()
        let task = Task {
            defer { continuation.finish() }
            if let value = await operation() { continuation.yield(value) }
        }
        defer { task.cancel() }
        var iterator = stream.makeAsyncIterator()
        let value = await iterator.next()
        return Task.isCancelled ? nil : value
    }
}
