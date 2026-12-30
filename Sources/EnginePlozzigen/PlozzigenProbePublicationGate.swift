import Foundation

import CoreModels

struct PlozzigenProbePublicationGate {
    private(set) var currentGeneration: UInt = 0
    private(set) var currentRange: SourceDynamicRange?
    private var isActive = false

    mutating func beginLoad() -> UInt {
        currentGeneration &+= 1
        currentRange = nil
        isActive = true
        return currentGeneration
    }

    mutating func invalidate() {
        currentGeneration &+= 1
        currentRange = nil
        isActive = false
    }

    mutating func record(
        _ range: SourceDynamicRange,
        generation: UInt
    ) -> Bool {
        guard accepts(generation) else { return false }
        currentRange = range
        return true
    }

    func accepts(_ generation: UInt) -> Bool {
        isActive && generation == currentGeneration
    }

    /// Aether can reach ready before load completion arrives, so requiring the loading state
    /// would reject a valid completion.
    func acceptsLoadCompletion(
        _ generation: UInt,
        engineHasError: Bool
    ) -> Bool {
        accepts(generation) && !engineHasError
    }
}
