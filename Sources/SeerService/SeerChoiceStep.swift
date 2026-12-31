import Foundation

package extension SeerRequestOptions {
    func showsServer(_ defaults: SeerRequestDefaults) -> Bool {
        if case .fixed = defaults.server { return true }
        return servers.count > 1 || (defaults.server == .ask && (failed || servers.isEmpty))
    }

    func showsQuality(_ defaults: SeerRequestDefaults) -> Bool {
        if case .fixed = defaults.quality { return true }
        return profiles.count > 1 || canAskForProfile || (defaults.quality == .ask && (failed || profiles.isEmpty && !tiersOnly))
    }
}

package extension SeerRequestQuality {
    func choiceLabel(mixed: Bool, locale: Locale) -> String {
        var parts = [serverName, profileName].compactMap { $0 }
        if parts.isEmpty || mixed {
            let tier = is4k ? "4K" : String(localized: LocalizedStringResource("Standard", locale: locale)) // l10n:content - Native option label rebuilt with the current locale and server-provided names.
            parts.insert(tier, at: 0)
        }
        return parts.joined(separator: " · ")
    }
}

package extension SeerAccountConnection {
    func choiceLabel(in connections: [SeerAccountConnection], locale: Locale) -> String { // l10n:content - Native menu boundary, recomputed with the current environment locale.
        let sameUser = connections.filter { $0.accountName == accountName && $0.baseURL == baseURL }
        var label = accountName
        if sameUser.count > 1 {
            switch credential {
            case .apiKey: label = String(localized: LocalizedStringResource("\(accountName) (API key)", locale: locale)) // l10n:content - Current-language menu title; the account name is content.
            case .session: label = String(localized: LocalizedStringResource("\(accountName) (Account)", locale: locale)) // l10n:content - Current-language menu title; the account name is content.
            }
        }
        if Set(connections.map(\.baseURL)).count > 1 {
            label += "\n\(name.isEmpty ? baseURL.absoluteString : name)"
        }
        return label
    }

    var configuredUserID: Int? {
        if case let .apiKey(_, id, _) = credential { return id }
        return nil
    }
}

@MainActor
public struct SeerChoiceStep: Identifiable {
    public let id: UUID
    public let heading: LocalizedStringResource
    public let detail: String? // l10n:content - Server address or profile-language help.
    public let options: [(id: UUID, label: String)]
    public let cancel: String

    package init(seer: SeerService, locale: Locale, id: UUID) {
        self.id = id
        let qualities = seer.pendingQualities
        let prompt: LocalizedStringResource
        if !seer.pendingRequestServers.isEmpty {
            let ask = seer.pendingAskEachTime
            prompt = ask == nil
                ? LocalizedStringResource("Choose a server", locale: locale)
                : LocalizedStringResource("Default server", locale: locale)
            detail = nil
            var choices = seer.pendingRequestServers.map { ($0.id, $0.server.label) }
            if let ask {
                choices.append((ask, String(localized: LocalizedStringResource("Ask each time", locale: locale)))) // l10n:content - UIKit action label rebuilt in the current profile language.
            }
            options = choices
        } else if let introduction = seer.pendingIntroduction {
            switch (introduction.isTV, introduction.scope) {
            case (false, .quality):
                prompt = LocalizedStringResource("How should movie quality be selected?", locale: locale)
            case (true, .quality):
                prompt = LocalizedStringResource("How should TV quality be selected?", locale: locale)
            case (false, .server):
                prompt = LocalizedStringResource("How should the movie server be selected?", locale: locale)
            case (true, .server):
                prompt = LocalizedStringResource("How should the TV server be selected?", locale: locale)
            case (false, .serverAndQuality):
                prompt = LocalizedStringResource("How should the server and quality be selected for movies?", locale: locale)
            case (true, .serverAndQuality):
                prompt = LocalizedStringResource("How should the server and quality be selected for TV?", locale: locale)
            case (_, .unavailable):
                prompt = LocalizedStringResource("Couldn’t load request options.", locale: locale)
            }
            let useDefault = (id: introduction.seerr, label: String(localized: LocalizedStringResource("Use Seerr default", locale: locale))) // l10n:content - UIKit action label in the profile language.
            if introduction.scope == .unavailable {
                detail = nil
                options = [useDefault]
            } else {
                detail = String(localized: LocalizedStringResource("Change this in Settings > Seerr.", locale: locale)) // l10n:content - Profile-language picker.
                options = [
                    (introduction.ask, String(localized: LocalizedStringResource("Ask every time", locale: locale))), // l10n:content - UIKit action label in the profile language.
                    useDefault,
                    (introduction.chooseDefault, String(localized: LocalizedStringResource("Choose a default", locale: locale))) // l10n:content - UIKit action label in the profile language.
                ]
            }
        } else if qualities.isEmpty {
            let connections = seer.profileConnections.connections
            let servers = Set(connections.map(\.baseURL))
            prompt = LocalizedStringResource("Request as", locale: locale)
            detail = servers.count == 1 ? servers.first?.absoluteString : nil
            let selected = seer.profileConnections.selected
            let ordered = (selected.map { [$0] } ?? []) + connections.filter { $0.id != selected?.id }
            options = ordered.map { ($0.id, $0.choiceLabel(in: connections, locale: locale)) }
        } else {
            if seer.choosingRequestDefault {
                prompt = qualities.contains { $0.serverName != nil }
                    ? LocalizedStringResource("Default server", locale: locale)
                    : LocalizedStringResource("Default quality", locale: locale)
            } else {
                prompt = qualities.contains { $0.serverName != nil }
                    ? LocalizedStringResource("Choose a server", locale: locale)
                    : LocalizedStringResource("Request quality", locale: locale)
            }
            detail = nil
            let mixed = Set(qualities.map(\.is4k)).count > 1
            options = qualities.map { ($0.id, $0.choiceLabel(mixed: mixed, locale: locale)) }
        }
        heading = prompt
        cancel = String(localized: LocalizedStringResource("Cancel", locale: locale)) // l10n:content - Shared native choice label.
    }
}
