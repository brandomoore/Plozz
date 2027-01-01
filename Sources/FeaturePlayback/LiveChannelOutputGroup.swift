#if canImport(AVFoundation)
import CoreModels
import Foundation

public enum LiveChannelOutputUnregister {
    @TaskLocal public static var isUnregistering = false
}

@MainActor
public final class LiveChannelOutputGroup {
    private var engines: [UUID: any LiveChannelEngine] = [:]
    private var audibleID: UUID?
    private var displayOwnerID: UUID?
    private var displayRequests: Set<UUID> = []
    private var fastJoinDisallowed: Set<UUID> = []
    private var bufferAdaptations: [UUID: LiveBufferAdaptationScope] = [:]
    private var displayModeResetTask: Task<Void, Never>?
    let displayMode: LiveTVDisplayModeController

    public init() { displayMode = LiveTVDisplayModeController() }

    init(displayMode: LiveTVDisplayModeController) { self.displayMode = displayMode }

    public func register(
        _ engine: any LiveChannelEngine, id: UUID, audible: Bool,
        allowsDisplayMatching: Bool = true, allowsFastJoin: Bool = true
    ) {
        if let previous = engines[id], previous !== engine {
            previous.configureLiveOutput(.init(
                isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true,
                allowsFastJoin: false
            ))
        }
        if allowsFastJoin { fastJoinDisallowed.remove(id) }
        else { fastJoinDisallowed.insert(id) }
        engine.configureLiveOutput(.init(
            isAudible: false, sharesAudioSession: true,
            suppressesDisplayMatching: true,
            allowsFastJoin: allowsFastJoin
        ))
        engines[id] = engine
        displayModeResetTask?.cancel()
        if allowsDisplayMatching { displayRequests.insert(id) }
        else { displayRequests.remove(id) }
        reconcileDisplayOwner(preferred: id)
        if audible { selectAudio(id) } else { applyPolicies() }
    }

    public func setDisplayMatchingAllowed(
        _ allowed: Bool, id: UUID, engine expectedEngine: (any LiveChannelEngine)? = nil
    ) {
        guard let engine = engines[id],
              expectedEngine == nil || expectedEngine === engine else { return }
        if allowed { displayRequests.insert(id) }
        else { displayRequests.remove(id) }
        reconcileDisplayOwner(preferred: id)
        applyPolicies()
    }

    public func setAudible(
        _ audible: Bool, id: UUID, engine expectedEngine: (any LiveChannelEngine)? = nil
    ) {
        guard let engine = engines[id],
              expectedEngine == nil || expectedEngine === engine else { return }
        if audible {
            selectAudio(id)
        } else if audibleID == id {
            audibleID = nil
            applyPolicies()
        }
    }

    func setFastJoinAllowed(_ allowed: Bool, id: UUID, engine: any LiveChannelEngine) {
        guard engines[id] === engine else { return }
        if allowed { fastJoinDisallowed.remove(id) }
        else { fastJoinDisallowed.insert(id) }
        applyPolicies()
    }

    public func setBufferAdaptation(_ scope: LiveBufferAdaptationScope?, id: UUID) {
        if let scope { bufferAdaptations[id] = scope }
        else { bufferAdaptations.removeValue(forKey: id) }
    }

    public func adaptiveCushionSeconds(for id: UUID) -> TimeInterval? {
        bufferAdaptations[id]?.targetSeconds()
    }

    public func unregister(_ id: UUID, engine expectedEngine: (any LiveChannelEngine)? = nil) {
        guard let engine = engines[id],
              expectedEngine == nil || expectedEngine === engine else { return }
        let ownedDisplay = displayOwnerID == id
        engines.removeValue(forKey: id)
        displayRequests.remove(id)
        fastJoinDisallowed.remove(id)
        bufferAdaptations.removeValue(forKey: id)
        if audibleID == id { audibleID = nil }
        reconcileDisplayOwner()
        LiveChannelOutputUnregister.$isUnregistering.withValue(true) {
            engine.configureLiveOutput(.init(
                isAudible: false,
                sharesAudioSession: !engines.isEmpty,
                suppressesDisplayMatching: !engines.isEmpty || !ownedDisplay,
                allowsFastJoin: false
            ))
        }
        applyPolicies()
        if engines.isEmpty { scheduleDisplayModeReset() }
    }

    private func scheduleDisplayModeReset() {
        displayModeResetTask?.cancel()
        displayModeResetTask = Task { @MainActor [weak self, displayMode] in
            try? await LiveTVTimer.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, self?.engines.isEmpty ?? true else { return }
            displayMode.reset()
        }
    }

    private func reconcileDisplayOwner(preferred: UUID? = nil) {
        if let displayOwnerID, displayRequests.contains(displayOwnerID) { return }
        if let preferred, displayRequests.contains(preferred) {
            displayOwnerID = preferred
        } else {
            displayOwnerID = displayRequests.sorted { $0.uuidString < $1.uuidString }.first
        }
    }

    private func selectAudio(_ id: UUID) {
        audibleID = nil
        applyPolicies()
        audibleID = id
        applyPolicies()
    }

    private func applyPolicies() {
        for (id, engine) in engines {
            engine.configureLiveOutput(.init(
                isAudible: id == audibleID,
                sharesAudioSession: true,
                suppressesDisplayMatching: id != displayOwnerID,
                allowsFastJoin: !fastJoinDisallowed.contains(id)
            ))
        }
    }
}
#endif
