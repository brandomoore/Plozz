import XCTest
import CoreModels
import FeatureAuth
@testable import FeatureShareOnboarding
@testable import AppShell

@MainActor
final class MediaShareTransportCatalogTests: XCTestCase {

    func testDescriptorAuthModesAreVaultAccepted() throws {
        for descriptor in MediaShareTransportCatalog.all {
            for mode in descriptor.authModes {
                for auth in vaultAuthentications(for: mode, descriptor: descriptor) {
                    XCTAssertNoThrow(
                        try MediaShareCredentialEnvelope(
                            transport: descriptor.kind,
                            authentication: auth,
                            trust: minimalTrust(for: descriptor)
                        ),
                        "\(descriptor.kind) should accept \(auth) for UI mode \(mode)"
                    )
                }
            }
        }
    }

    func testNoAuthModesMeansNoCredentials() throws {
        for descriptor in MediaShareTransportCatalog.all where descriptor.authModes.isEmpty {
            XCTAssertNoThrow(
                try MediaShareCredentialEnvelope(
                    transport: descriptor.kind,
                    authentication: .noCredentials,
                    trust: minimalTrust(for: descriptor)
                ),
                "\(descriptor.kind) has no UI auth modes but the vault won't take .noCredentials"
            )
        }
    }

    func testTrustKindMatchesVaultPinRules() throws {
        for descriptor in MediaShareTransportCatalog.all {
            switch descriptor.trust {
            case .sshHostKeyRequired:
                XCTAssertNoThrow(try envelope(descriptor, sshPinned: true))
                XCTAssertThrowsError(try envelope(descriptor, sshPinned: false))
            case .tlsLeafOnUntrusted:
                XCTAssertNoThrow(try envelope(descriptor, tlsPinned: true))
                XCTAssertNoThrow(try envelope(descriptor, tlsPinned: false))
            case .none:
                XCTAssertNoThrow(try envelope(descriptor))
            }
        }
    }

    func testCatalogCoversImplementedTransports() {
        let kinds = Set(MediaShareTransportCatalog.all.map(\.kind))
        XCTAssertTrue(kinds.contains(.smb))
        XCTAssertTrue(kinds.contains(.webDAV))
        XCTAssertTrue(kinds.contains(.nfs))
        XCTAssertTrue(kinds.contains(.sftp))
        XCTAssertTrue(kinds.contains(.ftp))
    }

    func testPreferredKindFavoursNativeFilesystem() {
        XCTAssertEqual(
            MediaShareTransportCatalog.preferredKind(among: [.webDAV, .smb]), .smb
        )
        XCTAssertEqual(
            MediaShareTransportCatalog.preferredKind(among: [.sftp, .nfs]), .nfs
        )
    }

    func testBlankGuestPolicyMatchesVault() {
        XCTAssertEqual(MediaShareTransportCatalog.descriptor(for: .smb)?.allowsBlankGuest, true)
        XCTAssertEqual(MediaShareTransportCatalog.descriptor(for: .webDAV)?.allowsBlankGuest, true)
        XCTAssertEqual(MediaShareTransportCatalog.descriptor(for: .sftp)?.allowsBlankGuest, false)
    }

    // MARK: - Helpers

    private func vaultAuthentications(
        for mode: MediaShareAuthMode,
        descriptor: TransportOnboardingDescriptor
    ) -> [MediaShareAuthentication] {
        switch mode {
        case .usernamePassword:
            var auths: [MediaShareAuthentication] = [.password(username: "u", password: "p")]
            if descriptor.allowsBlankGuest { auths.append(.anonymous) }
            return auths
        case .token:
            return [.bearer(token: "t")]
        }
    }

    private func minimalTrust(for descriptor: TransportOnboardingDescriptor) -> MediaShareTrustMaterial {
        switch descriptor.trust {
        case .sshHostKeyRequired:
            return MediaShareTrustMaterial(sshHostKeySHA256: try! fingerprint())
        case .tlsLeafOnUntrusted, .none:
            return MediaShareTrustMaterial()
        }
    }

    private func envelope(
        _ descriptor: TransportOnboardingDescriptor,
        tlsPinned: Bool = false,
        sshPinned: Bool = false
    ) throws -> MediaShareCredentialEnvelope {
        let auth: MediaShareAuthentication = descriptor.authModes.isEmpty
            ? .noCredentials
            : .anonymous
        var trust = MediaShareTrustMaterial()
        if tlsPinned { trust = MediaShareTrustMaterial(tlsLeafCertificateSHA256: try fingerprint()) }
        if sshPinned { trust = MediaShareTrustMaterial(sshHostKeySHA256: try fingerprint()) }
        let resolvedAuth: MediaShareAuthentication = descriptor.kind == .sftp
            ? .password(username: "u", password: "p")
            : auth
        return try MediaShareCredentialEnvelope(
            transport: descriptor.kind,
            authentication: resolvedAuth,
            trust: trust
        )
    }

    private func fingerprint() throws -> SHA256Fingerprint {
        try SHA256Fingerprint(bytes: Data(repeating: 0xAB, count: 32))
    }
}
