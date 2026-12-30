import Foundation
import Observation

public enum TMDBKeyValidationResult: Equatable, Sendable {
    case valid
    case invalid
    case unreachable
}

@MainActor
@Observable
public final class TMDBUserKeyModel {
    public enum VerifyState: Equatable, Sendable {
        case idle
        case verifying
        case valid
        case invalid
        case unreachable
    }

    public var draftKey: String = ""

    public private(set) var isConfigured: Bool

    public private(set) var verifyState: VerifyState = .idle

    public private(set) var storageErrorMessage: String?

    private let store: TMDBUserKeyStoring
    private let validator: @Sendable (String) async -> TMDBKeyValidationResult
    private let onCredentialSuperseded: @Sendable (String) async -> Void

    public init(
        store: TMDBUserKeyStoring,
        validator: @escaping @Sendable (String) async -> TMDBKeyValidationResult = { _ in .unreachable },
        onCredentialSuperseded: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.store = store
        self.validator = validator
        self.onCredentialSuperseded = onCredentialSuperseded
        self.isConfigured = store.load() != nil
    }

    private var trimmedDraft: String? {
        let trimmed = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var canSaveDraft: Bool { trimmedDraft != nil }

    public func saveDraft() async {
        guard let candidate = trimmedDraft else { return }
        let previous = store.load()
        do {
            try store.save(candidate)
        } catch {
            storageErrorMessage = "Couldn't save the key to the Keychain. Please try again."
            return
        }
        storageErrorMessage = nil
        isConfigured = store.load() != nil
        draftKey = ""
        verifyState = .idle
        if let previous, previous != candidate {
            await onCredentialSuperseded(previous)
        }
    }

    public func verify() async {
        guard let candidate = trimmedDraft ?? store.load() else {
            verifyState = .invalid
            return
        }
        verifyState = .verifying
        switch await validator(candidate) {
        case .valid: verifyState = .valid
        case .invalid: verifyState = .invalid
        case .unreachable: verifyState = .unreachable
        }
    }

    public func remove() async {
        let previous = store.load()
        do {
            try store.remove()
        } catch {
            storageErrorMessage = "Couldn't remove the key from the Keychain. Please try again."
            return
        }
        storageErrorMessage = nil
        isConfigured = false
        draftKey = ""
        verifyState = .idle
        if let previous {
            await onCredentialSuperseded(previous)
        }
    }
}
