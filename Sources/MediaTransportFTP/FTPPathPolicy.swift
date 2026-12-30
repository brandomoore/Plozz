import Foundation
import MediaTransportCore

public enum FTPPathPolicy {
    public static func normalizeRoot(_ rawRoot: String) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        let replaced = rawRoot.replacingOccurrences(of: "\\", with: "/")
        var components: [String] = []
        for component in replaced.split(separator: "/", omittingEmptySubsequences: true) {
            let value = String(component)
            guard value != ".", value != "..", !value.contains("\0") else {
                throw MediaTransportError.invalidInput(reason: "FTP root traversal")
            }
            components.append(value)
        }
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    public static func absolutePath(root: String, relative: String) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        let rootBase = try normalizeRoot(root)
        let trimmedRelative = relative.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var components: [String] = []
        for component in trimmedRelative.split(separator: "/", omittingEmptySubsequences: true) {
            let value = String(component)
            guard value != ".", value != "..", !value.contains("\0"),
                  !value.contains("\r"), !value.contains("\n") else {
                throw MediaTransportError.invalidInput(reason: "FTP path escapes root")
            }
            components.append(value)
        }
        guard !trimmedRelative.isEmpty else { return rootBase }
        if rootBase == "/" {
            return "/" + components.joined(separator: "/")
        }
        return rootBase + "/" + components.joined(separator: "/")
    }

    public static func childRelativePath(parent: String, name: String) throws -> String {  // l10n:content — throw-reason text is a developer diagnostic. Onboarding-probe callers (SFTPOnboardingProbe/FTPOnboardingProbe.classify) now log the raw reason via PlozzLog and show generic translated copy instead of displaying it — see PlozziOSAddSFTPShareView/PlozziOSAddFTPShareView/UnifiedAddShareModel.
        guard !name.isEmpty, name != ".", name != "..",
              !name.contains("/"), !name.contains("\0"),
              !name.contains("\r"), !name.contains("\n") else {
            throw MediaTransportError.protocolViolation(reason: "invalid FTP listing name")
        }
        let trimmedParent = parent.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmedParent.isEmpty ? name : trimmedParent + "/" + name
    }
}
