import CoreModels
import Foundation

public struct DirectShareDownloadSource: Codable, Sendable, Hashable {
    public var accountID: String
    public var sourceID: String
    public var credentialRevision: CredentialRevision
    public var relativePath: String
    public var representation: RemoteFileRepresentation
    public var container: String?
    public var mimeType: String?

    public init(
        accountID: String,
        sourceID: String,
        credentialRevision: CredentialRevision,
        relativePath: String,
        representation: RemoteFileRepresentation,
        container: String? = nil,
        mimeType: String? = nil
    ) {
        self.accountID = accountID
        self.sourceID = sourceID
        self.credentialRevision = credentialRevision
        self.relativePath = relativePath
        self.representation = representation
        self.container = container
        self.mimeType = mimeType
    }

    public func makeLocator() throws -> NetworkFileLocator {
        try NetworkFileLocator(
            accountID: accountID,
            sourceID: sourceID,
            credentialRevision: credentialRevision,
            relativePath: relativePath,
            representation: representation,
            formatHint: MediaFormatHint(container: container, mimeType: mimeType)
        )
    }
}

public extension DirectShareDownloadSource {
    init(
        locator: NetworkFileLocator,
        container: String? = nil,
        mimeType: String? = nil
    ) {
        self.init(
            accountID: locator.accountID,
            sourceID: locator.sourceID,
            credentialRevision: locator.credentialRevision,
            relativePath: locator.relativePath,
            representation: locator.representation,
            container: container,
            mimeType: mimeType
        )
    }
}
