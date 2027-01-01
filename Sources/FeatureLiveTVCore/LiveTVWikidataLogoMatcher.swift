import Foundation
import MetadataKit

struct LiveTVWikidataLogoMatcher: Sendable {
    private let snapshot = UUID()
    let entries: [WikidataLogoEntry]
    private let names: LiveTVTMDbLogoMatcher
    private let owners: [Int: (entryIndex: Int, isPrimaryLabel: Bool)]

    init(entries: [WikidataLogoEntry]) {
        self.entries = entries
        var pseudo: [TMDbNetworkEntry] = []
        var owners: [Int: (entryIndex: Int, isPrimaryLabel: Bool)] = [:]
        for (index, entry) in entries.enumerated() {
            owners[pseudo.count] = (index, true)
            pseudo.append(TMDbNetworkEntry(id: pseudo.count, name: entry.label))
            for name in entry.altLabels {
                owners[pseudo.count] = (index, false)
                pseudo.append(TMDbNetworkEntry(id: pseudo.count, name: name))
            }
        }
        self.names = LiveTVTMDbLogoMatcher(networks: pseudo, usesCuratedTMDbIDs: false)
        self.owners = owners
    }

    func match(_ query: LiveTVTMDbChannelQuery, country: String) -> WikidataLogoEntry? {
        select(names.candidates(for: candidateQuery(for: query, country: country)), country: country, queryName: query.name)
    }

    func match(_ request: LiveTVLogoRequest, country: String, date: Date,
               lookup: inout LiveTVArtworkLookup<WikidataLogoEntry>) -> WikidataLogoEntry? {
        let candidates = names.candidates(for: candidateQuery(for: request.query, country: country))
        guard !candidates.isEmpty else { return nil }
        let key = request.artworkIdentity.flatMap { $0.country == country ? $0 : nil }
        if let hit = lookup.result(for: key, date: date, snapshot: snapshot, candidates: candidates) { return hit }
        guard let entry = select(candidates, country: country, queryName: request.query.name) else { return nil }
        lookup.record(entry, for: key, date: date, snapshot: snapshot, candidates: candidates)
        return entry
    }

    private func candidateQuery(for query: LiveTVTMDbChannelQuery, country: String) -> LiveTVTMDbChannelQuery {
        guard LiveTVTMDbLogoMatcher.country(for: query) == nil else { return query }
        return LiveTVTMDbChannelQuery(name: query.name, groups: query.groups, country: country)
    }

    private func select(_ candidates: [LiveTVTMDbCandidate], country: String, queryName: String) -> WikidataLogoEntry? {
        var best: [Int: (candidate: LiveTVTMDbCandidate, matchedName: String, isPrimary: Bool)] = [:]
        for candidate in candidates {
            guard let owner = owners[candidate.networkID] else { continue }
            if let existing = best[owner.entryIndex] {
                if existing.candidate.confidence > candidate.confidence { continue }
                if existing.candidate.confidence == candidate.confidence, existing.isPrimary || !owner.isPrimaryLabel { continue }
            }
            let entryLabel = entries[owner.entryIndex].label
            best[owner.entryIndex] = (
                LiveTVTMDbCandidate(
                    networkID: owner.entryIndex, networkName: entryLabel,
                    confidence: candidate.confidence, rule: candidate.rule
                ),
                candidate.networkName,
                owner.isPrimaryLabel
            )
        }
        let primaryScores = Set(best.values.filter(\.isPrimary).map(\.candidate.confidence))
        let allCandidates = best.values.filter {
            $0.isPrimary || !primaryScores.contains($0.candidate.confidence)
        }.map(\.candidate)
        let countries = Dictionary(uniqueKeysWithValues: best.keys.map { ($0, Optional(country)) })
        var selected = LiveTVTMDbLogoMatcher.select(
            from: allCandidates, originCountries: countries, channelCountry: country
        )
        if selected == nil {
            let primaryOnly = best.values.filter(\.isPrimary).map(\.candidate)
            if !primaryOnly.isEmpty, primaryOnly.count < allCandidates.count {
                selected = LiveTVTMDbLogoMatcher.select(
                    from: primaryOnly, originCountries: countries, channelCountry: country
                )
            }
        }
        guard let selected, let matched = best[selected.networkID] else { return nil }
        let entry = entries[selected.networkID]
        let tied = best.filter {
            $0.value.candidate.confidence == selected.confidence && $0.value.isPrimary == matched.isPrimary
        }
        let sharedFile = Self.normalizedFile(entry.file)
        if tied.contains(where: { Self.normalizedFile(entries[$0.key].file) != sharedFile }) {
            return nil
        }
        let winner = tied.min { entries[$0.key].qid < entries[$1.key].qid }
        let winningIndex = winner?.key ?? selected.networkID
        let winningEntry = entries[winningIndex]
        let winningMatched = winner?.value ?? matched
        let unmatchedCallSignFile: Bool
        if country == "US" || country == "CA",
           let callSign = Self.northAmericanCallSign(of: winningEntry.label),
           !Self.queryContainsCallSign(queryName, callSign: callSign) {
            unmatchedCallSignFile = Self.fileNamesAnotherBrand(
                file: winningEntry.file, label: callSign, matchedName: winningMatched.matchedName
            )
        } else {
            unmatchedCallSignFile = false
        }
        if unmatchedCallSignFile { return nil }
        if Self.fileNamesAnotherBrand(file: winningEntry.file, label: winningEntry.label, matchedName: winningMatched.matchedName) {
            let isCrossBorderCA = country == "CA" && LiveTVTMDbLogoMatcher.isCrossBorderNetwork(winningMatched.matchedName)
            let isDirectMatch: Bool
            switch winningMatched.candidate.rule {
            case .exactName, .alternateName, .alias: isDirectMatch = true
            case .collapsedName, .family, .groupBrand, .affiliate, .curated: isDirectMatch = false
            }
            if isCrossBorderCA || !isDirectMatch {
                return nil
            }
        }
        return winningEntry
    }

    private static let callSignSuffixes = ["-TV", "-DT", "-CD", "-LD"]

    static func northAmericanCallSign(of label: String) -> String? {
        var upper = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        for suffix in callSignSuffixes where upper.hasSuffix(suffix) {
            upper.removeLast(suffix.count)
            break
        }
        let bytes = Array(upper.utf8)
        guard bytes.count == 4,
              bytes[0] == 0x4B || bytes[0] == 0x57 || bytes[0] == 0x43,
              bytes.allSatisfy({ $0 >= 0x41 && $0 <= 0x5A }),
              !LiveTVGuideStationData.unbracketedNotCallSigns.contains(upper) else { return nil }
        return upper
    }

    private static func queryContainsCallSign(_ queryName: String, callSign: String) -> Bool {
        queryName.uppercased()
            .split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
            .contains { $0 == callSign }
    }

    private static func normalizedFile(_ file: String) -> String {
        file.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
    }

    static func fileNamesAnotherBrand(file: String, label: String, matchedName: String) -> Bool {
        let matched = compact(matchedName), labelKey = compact(label)
        guard !matched.isEmpty, !labelKey.isEmpty, matched != labelKey, !labelKey.contains(matched) else { return false }
        var stem = file
        if let dot = stem.lastIndex(of: ".") { stem = String(stem[..<dot]) }
        let fileKey = compact(stem)
        return !fileKey.contains(matched) && fileKey.contains(labelKey)
    }

    private static func compact(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }
}
