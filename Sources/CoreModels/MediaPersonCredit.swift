import Foundation

public extension MediaProvider {
    /// An unscoped person endpoint can't prove membership when a library is hidden.
    func libraryCredits(for person: MediaPerson, own: Bool, limit: Int,
                        excludingLibraries disabled: [String]) async throws -> [MediaItem] {
        if disabled.isEmpty {
            if own { return try await items(withPerson: person.id, limit: limit) }
            return try await items(withPersonNamed: person.name, limit: limit)
        }
        let page = try await searchIncludingCredits(query: person.name, limit: limit, excludingLibraries: disabled)
        return page.items.filter { item in
            item.people.contains { own ? $0.id == person.id : $0.name.localizedCaseInsensitiveCompare(person.name) == .orderedSame }
        }
    }
}

public enum MediaCrewRole: Int, CaseIterable, Sendable {
    case director, creator, writer, producer, executiveProducer, composer, music

    public init?(kind: String?) {
        switch kind?.lowercased().filter(\.isLetter) {
        case "director": self = .director
        case "creator": self = .creator
        case "writer", "screenplay", "story", "teleplay": self = .writer
        case "producer": self = .producer
        case "executiveproducer": self = .executiveProducer
        case "composer", "originalmusiccomposer": self = .composer
        case "music": self = .music
        default: return nil
        }
    }

    public var title: LocalizedStringResource {
        switch self {
        case .director: "Director"
        case .creator: "Creator"
        case .writer: "Writer"
        case .producer: "Producer"
        case .executiveProducer: "Executive Producer"
        case .composer: "Composer"
        case .music: "Music"
        }
    }
}

/// A detail-rail presentation, not a replacement for the source's person route.
public struct MediaPersonCredit: Identifiable, Equatable, Sendable {
    public let id: String
    public private(set) var person: MediaPerson
    public private(set) var characters: [String]
    public private(set) var crewRoles: [MediaCrewRole]
    public private(set) var isCast: Bool

    public func caption(locale: Locale) -> String? {
        let roles = crewRoles.map {
            var title = $0.title
            title.locale = locale
            return String(localized: title) // l10n:content - Joins role labels at render time using the view's current locale.
        }
        let lines = [characters.joined(separator: ", "), roles.joined(separator: ", ")]
            .filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    public static func ordered(_ people: [MediaPerson]) -> [Self] {
        let people = people.filter { $0.isCast || MediaCrewRole(kind: $0.kind) != nil }
        var parents = Array(people.indices)
        var identities: [String: Int] = [:]
        func root(_ index: Int) -> Int {
            var current = index
            while parents[current] != current {
                parents[current] = parents[parents[current]]
                current = parents[current]
            }
            return current
        }
        // Resolve all aliases first: a later credit can join two earlier groups.
        for (index, person) in people.enumerated() {
            var aliases = ["id:\(person.id)"]
            if let identity = person.creditIdentity, !identity.isEmpty { aliases.append("id:\(identity)") }
            if let external = person.externalID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !external.isEmpty { aliases.append("external:\(external)") }
            for alias in aliases {
                if let previous = identities[alias] {
                    let left = root(index), right = root(previous)
                    parents[max(left, right)] = min(left, right)
                } else {
                    identities[alias] = index
                }
            }
        }
        var credits: [Self] = []
        var positions: [Int: Int] = [:]
        for (sourceIndex, person) in people.enumerated() {
            let identity = root(sourceIndex)
            let role = MediaCrewRole(kind: person.kind)
            let character = person.isCast
                ? person.role?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
            if let index = positions[identity] {
                credits[index].isCast = credits[index].isCast || person.isCast
                if credits[index].person.imageURL == nil { credits[index].person.imageURL = person.imageURL }
                if let character, !character.isEmpty, !credits[index].characters.contains(character) {
                    credits[index].characters.append(character)
                }
                if let role, !credits[index].crewRoles.contains(role) {
                    credits[index].crewRoles.append(role)
                    credits[index].crewRoles.sort { $0.rawValue < $1.rawValue }
                }
            } else {
                positions[identity] = credits.count
                credits.append(Self(
                    id: person.id, person: person,
                    characters: character.flatMap { $0.isEmpty ? nil : [$0] } ?? [],
                    crewRoles: role.map { [$0] } ?? [], isCast: person.isCast
                ))
            }
        }
        let cast = credits.filter(\.isCast)
        let leading = Array(cast.prefix(7))
        var shown = Set(leading.map(\.id))
        let crew = credits.enumerated()
            .filter { !$0.element.crewRoles.isEmpty && !shown.contains($0.element.id) }
            .sorted {
                let left = $0.element.crewRoles[0].rawValue
                let right = $1.element.crewRoles[0].rawValue
                return left == right ? $0.offset < $1.offset : left < right
            }
            .map(\.element)
        var featuredCrew: [Self] = []
        var representedRoles = Set(leading.flatMap(\.crewRoles))
        let roleGroups: [[MediaCrewRole]] = [
            [.director, .creator], [.writer], [.producer, .executiveProducer], [.composer, .music]
        ]
        for roles in roleGroups where representedRoles.isDisjoint(with: roles) {
            guard let person = crew.first(where: {
                !shown.contains($0.id) && $0.crewRoles.contains(where: roles.contains)
            }) else { continue }
            featuredCrew.append(person)
            shown.insert(person.id)
            representedRoles.formUnion(person.crewRoles)
        }
        let remainingCast = cast.filter { !shown.contains($0.id) }
        shown.formUnion(remainingCast.map(\.id))
        var ordered = leading + featuredCrew + remainingCast + crew.filter { !shown.contains($0.id) }
        if let index = ordered.firstIndex(where: { $0.crewRoles.contains(.director) }), index != 0 {
            let director = ordered.remove(at: index)
            ordered.insert(director, at: 0)
        }
        return ordered
    }
}

extension MediaItem {
    public var detailCredits: [MediaPersonCredit] { MediaPersonCredit.ordered(people) }
}
