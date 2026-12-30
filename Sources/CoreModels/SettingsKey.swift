import Foundation

/// The primary profile uses the unsuffixed key so existing installations keep their settings
/// without migration.
public enum SettingsKey {
    public static func scoped(_ base: String, namespace: String?) -> String {
        guard let namespace, !namespace.isEmpty else { return base }
        return base + "." + namespace
    }
}
