import Foundation
import CoreModels

public enum AppInfo {
    public static var version: String {
        AppVersionIdentity.current.displayVersion
    }

    public static var marketingVersion: String { AppVersionIdentity.current.marketingVersion }

    public static var build: String {
        AppVersionIdentity.current.build
    }

    public static var displayBuild: String { AppVersionIdentity.current.displayBuild }

    public static let repoURLString = AppLinks.repository.absoluteString
}
