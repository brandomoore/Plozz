import Foundation

public enum PlozzLocalStorage {
    public static func baseDirectory(fileManager: FileManager = .default) -> URL {
        for domain in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
            if let url = try? fileManager.url(for: domain, in: .userDomainMask, appropriateFor: nil, create: true) {
                return url
            }
        }
        return fileManager.temporaryDirectory
    }
}
