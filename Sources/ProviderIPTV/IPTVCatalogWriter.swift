import CoreModels
import Foundation

actor IPTVCatalogWriter {
    private let catalog: IPTVCatalog

    init(url: URL, key: Data, storageLifecycle: ApplicationStorageLifecycle) throws {
        catalog = try IPTVCatalog(url: url, key: key, storageLifecycle: storageLifecycle)
    }

    func write<T: Sendable>(_ body: @Sendable (IPTVCatalog) throws -> T) throws -> T {
        try body(catalog)
    }
}
