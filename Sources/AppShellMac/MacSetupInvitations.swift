#if os(macOS)
import CoreModels
import FeatureSyncSetup
import ImageIO
import SwiftUI
import Vision

enum MacSetupInvitation: Equatable, Sendable {
    case receive(SyncSetupSourceInvite)
    case send(SyncPairingInvite)

    init?(_ text: String) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count <= 8192, let url = URL(string: value), Self.recognizes(url) else { return nil }
        if let invite = SyncSetupSourceInvite.decode(value) {
            self = .receive(invite)
        } else if let invite = SyncPairingInvite.decode(value),
                  invite.context.protocolVersion == SyncPairingContext.currentProtocolVersion,
                  invite.context.kind == SyncPairingContext.setupKind, (1...63).contains(invite.serviceName.utf8.count) {
            self = .send(invite)
        } else { return nil }
    }

    static func recognizes(_ url: URL) -> Bool {
        if url.absoluteString.hasPrefix(SyncPairingInvite.legacyScheme) { return true }
        return url.scheme == "https" && url.host == "plozz.app" && url.path == "/pair"
            && url.user == nil && url.password == nil && url.port == nil
    }

    var isCurrent: Bool {
        switch self {
        case .receive(let invite): invite.isUsable()
        case .send(let invite): !invite.context.isExpired()
        }
    }

    @concurrent static func readQR(from url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 24 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048
              ] as CFDictionary) else { throw AppError.invalidResponse }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        try Task.checkCancellation()
        guard let results = request.results, results.count == 1,
              let text = results.first?.payloadStringValue, let invite = Self(text) else { throw AppError.invalidResponse }
        return invite
    }
}

extension MacSession {
    var canPresentDeviceSetup: Bool {
        !offlineMode && !OfflineMode.shared.isEnabled && canPresentStartupSheet
    }

    var canPresentStartupSheet: Bool {
        !busy && player == nil && musicPanel == nil
            && !choosingServer && !importing && !switchingProfile && failure == nil
            && !cloud.needsChoice && (cloud.service == nil || cloud.restoration.phase == .hidden)
            && !cloud.status.isRecovering && !cloud.starting && !cloud.syncingManually
            && cloud.credentials?.publicationPermission == nil
    }

    func receiveURL(_ url: URL) {
        guard !offlineMode else { return }
        if !setupInvitations.receive(url, in: self) { mediaLinks.receive(url, in: self) }
    }
}

@MainActor @Observable
final class MacSetupInvitations {
    private struct Pending {
        let invite: MacSetupInvitation
        var viewer: ObjectIdentifier?
    }

    private var pending: Pending?
    private(set) var active: MacSetupPairing?
    var hasInvitation: Bool { pending != nil || active != nil }

    @discardableResult
    func receive(_ url: URL, in session: MacSession) -> Bool {
        guard MacSetupInvitation.recognizes(url) else { return false }
        guard active == nil, !session.offlineMode, !session.switchingProfile else { return true }
        pending = nil
        guard let invite = MacSetupInvitation(url.absoluteString) else {
            session.failure = "That doesn't look like a Plozz setup link."
            return true
        }
        pending = Pending(invite: invite, viewer: session.viewer.map(ObjectIdentifier.init))
        advance(in: session)
        return true
    }

    enum Admission: Equatable { case waiting, bind(ObjectIdentifier), reject, ready }

    func admission(in session: MacSession) -> Admission {
        guard let pending else { return .waiting }
        guard !session.offlineMode, !OfflineMode.shared.isEnabled, !session.switchingProfile else { return .reject }
        guard session.store != nil else { return session.failure == nil ? .waiting : .reject }
        guard let viewer = session.viewer, session.activeProfile?.isKids == false else { return .reject }
        if let owner = pending.viewer {
            guard owner == ObjectIdentifier(viewer) else { return .reject }
        } else { return .bind(ObjectIdentifier(viewer)) }
        guard session.canPresentDeviceSetup else { return .waiting }
        return session.canManageSync ? .ready : .reject
    }

    func advance(in session: MacSession) {
        switch admission(in: session) {
        case .waiting: return
        case .bind(let viewer):
            pending?.viewer = viewer
            advance(in: session)
        case .reject: pending = nil
        case .ready:
            guard let invite = pending?.invite else { return }
            pending = nil
            guard invite.isCurrent else { session.failure = "The setup code expired. Try again."; return }
            present(.review(invite), in: session, fromSettings: false)
        }
    }

    func present(_ mode: MacSetupPairing.Mode, in session: MacSession, fromSettings: Bool = true) {
        guard active == nil, pending == nil else { return }
        do {
            active = try MacSetupPairing(model: session.cloud.makePairingModel(), mode: mode,
                                         fromSettings: fromSettings, canExport: !session.accounts.isEmpty)
        } catch {
            if fromSettings { session.cloud.problem = "Setup didn't complete. Please try again." }
            else { session.failure = "Setup didn't complete. Please try again." }
        }
    }

    func presentation(fromSettings: Bool) -> Binding<MacSetupPairing?> {
        Binding(get: { self.active?.fromSettings == fromSettings ? self.active : nil }, set: { value in
            if value == nil, self.active?.fromSettings == fromSettings { self.cancel() }
        })
    }

    func cancel() {
        pending = nil
        active?.cancel()
        active = nil
    }
}

@MainActor @Observable
final class MacSetupPairing: Identifiable {
    enum Mode {
        case receive(SyncedAccountDescriptor?)
        case send(SyncPairingRendezvous?)
        case open
        case review(MacSetupInvitation)
    }

    let model: SyncSetupPairingModel
    let fromSettings: Bool
    let canExport: Bool
    var mode: Mode
    private(set) var cancelled = false
    @ObservationIgnored private var operation: Task<Void, Never>?

    init(model: SyncSetupPairingModel, mode: Mode, fromSettings: Bool, canExport: Bool) {
        self.model = model
        self.mode = mode
        self.fromSettings = fromSettings
        self.canExport = canExport
    }

    var server: SyncedAccountDescriptor? {
        if case .receive(let server) = mode { return server }
        return nil
    }

    func start(_ action: @escaping @MainActor (SyncSetupPairingModel) async -> Void) {
        guard !cancelled, operation == nil, model.phase == .idle, model.canSend else { return }
        operation = Task { [weak self, model] in
            guard !Task.isCancelled, model.canSend else { return }
            await action(model)
            self?.operation = nil
        }
    }

    func confirm(_ invitation: MacSetupInvitation) {
        guard case .review(invitation) = mode, invitation.isCurrent else { return }
        if case .send = invitation, !canExport { return }
        start { model in
            switch invitation {
            case .receive(let source): await model.startReceiving(sourceInvite: source)
            // A saved QR can be forwarded, just like a link. Always compare the codes.
            case .send(let target): await model.send(deepLink: target.encoded())
            }
        }
    }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        operation?.cancel()
        operation = nil
        model.stopDiscovery()
        model.cancelSending()
        switch model.phase {
        case .waitingForPeer, .applying: model.stopReceiving()
        default: break
        }
    }
}
#endif
