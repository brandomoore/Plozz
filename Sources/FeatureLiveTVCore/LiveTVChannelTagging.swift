import CoreModels
import Foundation

struct LiveTVChannelTagging {
    static let vocabulary: [String] = {
        var seen = Set<String>()
        return LiveTVFilterTagCatalog.all.map(\.id).filter { seen.insert($0).inserted }
    }()
    private static let slotByID: [String: Int] = Dictionary(uniqueKeysWithValues: vocabulary.enumerated().map { ($0.element, $0.offset) })
    private static let regionSlot: [String: Int] = Dictionary(
        uniqueKeysWithValues: LiveTVPlaceNames.tagPlaces.compactMap { place in
            slotByID[LiveTVFilterTagCatalog.regionTagID(place)].map { (place, $0) }
        })
    private static func slot(_ title: String) -> Int { slotByID[LiveTVFilterTagCatalog.tagID(title)]! }
    private static func slots(_ titles: String...) -> [Int] { titles.map(slot) }

    private struct GroupTagInfo {
        var slots: [Int]
        var countryCodes: [String]
        var regionSlots: [Int]
        var languageSlots: [Int]
        var isPPV: Bool
        var isExplicitlyCountryless: Bool
        var groupPrefix: String
        var isLoopGroup: Bool
        var isLuxplayGroup: Bool
    }

    private struct CountryResolution {
        var codes: [String]
        var slots: [Int]
    }

    private var stamps = [Int](repeating: -1, count: LiveTVChannelTagging.vocabulary.count)
    private var stamp = 0
    private var groupInfos: [String: GroupTagInfo] = [:]
    private var countryLists: [String: CountryResolution] = [:]
    private var languageLists: [String: [Int]] = [:]

    mutating func storedSlots(
        for channel: LiveTVChannel, measured: (LiveTVChannel) -> LiveChannelResolutionLabel?, into result: inout [Int]
    ) {
        if channel.isSectionMarker { return }
        stamp += 1
        func add(_ slots: [Int]) { for slot in slots where stamps[slot] != stamp { stamps[slot] = stamp; result.append(slot) } }

        var resolvedCountries: [String] = []
        var hasExplicitLanguage = false
        var hasGroupRegion = false

        let namePrefixCountry = channel.tags.lazy.compactMap(\.country).first?.uppercased()
        let explicitProviderCountry: String? = {
            guard let country = channel.country, !country.isEmpty else { return nil }
            if let namePrefixCountry, country.trimmingCharacters(in: .whitespaces).uppercased() == namePrefixCountry {
                return nil
            }
            return country
        }()
        if let country = explicitProviderCountry {
            let resolved = countryResolution(list: country)
            resolvedCountries.append(contentsOf: resolved.codes)
            add(resolved.slots)
        }
        if let language = channel.language {
            let slots = languageSlots(list: language)
            if !slots.isEmpty { hasExplicitLanguage = true }
            add(slots)
        }
        for tag in channel.tags {
            if let code = tag.language {
                let slots = languageSlots(list: code)
                if !slots.isEmpty { hasExplicitLanguage = true }
                add(slots)
            }
        }
        if Self.isUltraHD(tags: channel.tags, measured: measured(channel)) { add([Self.ultraHD]) }
        if channel.eventSlot != nil { add([Self.liveEvents]) }

        let hadProviderCountry = !resolvedCountries.isEmpty
        var groupHasPPV = false
        var groupHasAsiaPrefix = false
        var groupIsLoop = false
        var groupIsLuxplay = false
        var countrylessPrefixes: Set<String> = []
        for group in channel.categories {
            let info = groupInfo(group)
            add(info.slots)
            if info.isPPV { groupHasPPV = true }
            if info.isLoopGroup { groupIsLoop = true }
            if info.isLuxplayGroup { groupIsLuxplay = true }
            if info.groupPrefix == "ASIA" { groupHasAsiaPrefix = true }
            if info.isExplicitlyCountryless, !info.groupPrefix.isEmpty {
                countrylessPrefixes.insert(info.groupPrefix)
            }
            if !info.languageSlots.isEmpty {
                hasExplicitLanguage = true
                add(info.languageSlots)
            }
            if !hadProviderCountry {
                for code in info.countryCodes {
                    resolvedCountries.append(code)
                    add(Self.countryTagSlots(forNormalizedCode: code))
                }
                if !info.regionSlots.isEmpty {
                    hasGroupRegion = true
                    add(info.regionSlots)
                }
            }
        }

        if resolvedCountries.isEmpty, !hasGroupRegion {
            if let country = channel.country, !countrylessPrefixes.contains(country.trimmingCharacters(in: .whitespaces).uppercased()) {
                let resolved = countryResolution(list: country)
                resolvedCountries.append(contentsOf: resolved.codes)
                add(resolved.slots)
            } else {
                for tag in channel.tags {
                    if let code = tag.country, !countrylessPrefixes.contains(code.uppercased()) {
                        let resolved = countryResolution(list: code)
                        resolvedCountries.append(contentsOf: resolved.codes)
                        add(resolved.slots)
                    }
                }
            }
        }

        var namesPlace = false
        if let tableCountry = resolvedCountries.first(where: { LiveTVPlaceNames.countryTables[$0] != nil }) {
            for place in LiveTVChannelRegion.places(for: channel, country: tableCountry) {
                namesPlace = true
                if let slot = Self.regionSlot[place] { add([slot]) }
            }
        } else if resolvedCountries.isEmpty || resolvedCountries.contains(where: { $0 == "CA" || $0 == "US" }) {
            let country = resolvedCountries.first { $0 == "CA" || $0 == "US" }
            for place in LiveTVChannelRegion.places(for: channel, country: country) {
                namesPlace = true
                if let slot = Self.regionSlot[place] { add([slot]) }
            }
        }

        let nameFolded = channel.name.utf8.allSatisfy { $0 < 128 }
            ? channel.name : channel.name.folding(options: [.diacriticInsensitive], locale: nil)
        let nameTokens = Self.tokens(nameFolded)
        let isPPVOrEvent = channel.eventSlot != nil || groupHasPPV || nameTokens.contains("PPV")
        let isShowLoop = groupIsLoop || nameTokens.first == "24/7" || (nameTokens.count >= 2 && nameTokens[1] == "24/7")
        if isShowLoop { add([Self.twentyFourSeven]) }

        if !hasExplicitLanguage {
            for token in nameTokens {
                if let langSlot = Self.nameLanguageOverrideTokens[token] {
                    add([langSlot])
                    hasExplicitLanguage = true
                }
            }
        }

        let suppressEnglishDefault = groupHasAsiaPrefix || (namePrefixCountry.map { Self.nonEnglishPrefixCountries.contains($0) } == true)
        if !hasExplicitLanguage {
            if resolvedCountries.contains("CA") {
                let isFrenchCA = Self.isFrenchCanadianChannel(tokens: nameTokens, isEvent: channel.eventSlot != nil)
                add([Self.languageSlot[isFrenchCA ? "FR" : "EN"]!])
            }
            for code in resolvedCountries {
                if let language = Self.defaultLanguageSlotByCountry[code] {
                    if suppressEnglishDefault, language == Self.languageSlot["EN"] { continue }
                    add([language])
                }
            }
        }

        let groupAlreadyHasSports = stamps[Self.sports] == stamp
        let groupAlreadyHasBasketball = stamps[Self.basketball] == stamp
        let skipNameSports = isShowLoop && !groupAlreadyHasSports
        let isFinnish = resolvedCountries.contains("FI") || nameTokens.contains("URHEILU") || namePrefixCountry == "FL"
        var sportsFound = false
        for token in nameTokens {
            if !skipNameSports {
                if let sports = Self.nameSportTokens[token] { add(sports); sportsFound = true }
                if Self.nameSportsOnlyTokens.contains(token) { sportsFound = true }
                if token.hasPrefix("CANAL+LIVE") { sportsFound = true }
            }
            if !isPPVOrEvent, let genres = Self.nameGenreTokens[token] {
                if token == "MTV", isFinnish { continue }
                add(genres)
            }
            if groupIsLuxplay, let genres = Self.genreTokens[token] {
                add(genres)
            }
            switch token {
            case "PPV": add([Self.payPerView])
            case "24/7": add([Self.twentyFourSeven])
            default: break
            }
        }
        if !isPPVOrEvent {
            add(Self.nameGenrePhrases(in: nameTokens, isPPVOrEvent: isPPVOrEvent))
        }
        if !skipNameSports {
            let phraseSports = Self.nameSportPhrases(in: nameTokens, hasBasketballContext: groupAlreadyHasBasketball)
            if !phraseSports.isEmpty { add(phraseSports); sportsFound = true }
        }
        let matchedNetworks = Self.networks(
            in: nameTokens, isPPVOrEvent: isPPVOrEvent, isShowLoop: isShowLoop,
            namePrefixCountry: namePrefixCountry, resolvedCountries: resolvedCountries
        )
        add(matchedNetworks)
        for net in matchedNetworks {
            if let implied = Self.networkImpliedGenres[net] {
                if implied.contains(Self.sports) { sportsFound = true }
                add(implied)
            }
        }
        if channel.eventSlot != nil || sportsFound || stamps[Self.sports] == stamp { add(Self.sports(of: channel)) }
        if sportsFound { add([Self.sports]) }

        if namesPlace, stamps[Self.news] == stamp, Self.isLocalNetworkStation(nameTokens),
           let index = result.lastIndex(of: Self.news) {
            result.remove(at: index)
            stamps[Self.news] = -1
        }
    }

    private static let localStationNetworks: Set<String> = ["CBC", "CTV", "CTV2"]
    private static let newsServiceWords: Set<String> = ["CHANNEL", "NETWORK", "NET", "NEWSNET", "LIVE", "EVENT", "EVENTS", "24/7"]

    private static func isLocalNetworkStation(_ tokens: [String]) -> Bool {
        tokens.contains { localStationNetworks.contains($0) } && !tokens.contains { newsServiceWords.contains($0) }
    }

    static func countryTag(forRegion code: String) -> LiveTVFilterTag? {
        let key = code.uppercased()
        guard let normalized = countryCodes[key], let title = countryTitleByCode[normalized] else { return nil }
        return LiveTVFilterTagCatalog.all.first { $0.title == title && $0.section == .countryRegion }
    }

    private static func countryTagSlots(forNormalizedCode code: String) -> [Int] {
        var found: [Int] = []
        if let slot = countrySlot[code] { found.append(slot) }
        if arabicRegion.contains(code) { found.append(arabic) }
        if africaRegion.contains(code) { found.append(africa) }
        if latinAmericaRegion.contains(code) { found.append(latinAmerica) }
        if balkansRegion.contains(code) { found.append(balkans) }
        return found
    }

    private mutating func countryResolution(list: String) -> CountryResolution {
        if let known = countryLists[list] { return known }
        var codes: [String] = []
        var found: [Int] = []
        for value in LiveTVChannel.metadataValues(list) {
            let key = value.uppercased()
            guard let code = Self.countryCodes[key] ?? Self.countryNames[key] else { continue }
            codes.append(code)
            found.append(contentsOf: Self.countryTagSlots(forNormalizedCode: code))
        }
        let resolution = CountryResolution(codes: codes, slots: found)
        countryLists[list] = resolution
        return resolution
    }

    private mutating func languageSlots(list: String) -> [Int] {
        if let known = languageLists[list] { return known }
        let found = LiveTVChannel.metadataValues(list).compactMap { value -> Int? in
            let folded = value.folding(options: [.diacriticInsensitive], locale: nil).uppercased()
            return Self.languageSlot[folded]
        }
        languageLists[list] = found
        return found
    }

    private static func isUltraHD(tags: [IPTVChannelTag], measured: LiveChannelResolutionLabel?) -> Bool {
        if let measured { return measured.isUltraHD }
        return tags.contains(where: \.isUltraHighDefinition)
    }

    private mutating func groupInfo(_ group: String) -> GroupTagInfo {
        if let known = groupInfos[group] { return known }
        let words = Self.groupTokens(group)
        let wordSet = Set(words)
        let isPPV = wordSet.contains("PPV")
        let hasSportWord = wordSet.contains("SPORT") || wordSet.contains("SPORTS") || wordSet.contains("SPORTOWE") || wordSet.contains("SPOR")
        var found: [Int] = []
        for token in words {
            if token == "DISNEY", isPPV { continue }
            if token == "TNT", hasSportWord { continue }
            if let slots = Self.genreTokens[token] { found.append(contentsOf: slots) }
            if let slots = Self.nameSportTokens[token] { found.append(contentsOf: slots); found.append(Self.sports) }
            if Self.groupSportsPackTokens.contains(token) { found.append(Self.sports) }
            switch token {
            case "PPV": found.append(Self.payPerView)
            case "RADIO": found.append(Self.radio)
            case "24/7": found.append(Self.twentyFourSeven)
            default: break
            }
        }
        let phraseSports = Self.nameSportPhrases(in: words, hasBasketballContext: false)
        if !phraseSports.isEmpty { found.append(contentsOf: phraseSports); found.append(Self.sports) }
        if Self.groupSportsPackPhrases(in: words) { found.append(Self.sports) }
        found.append(contentsOf: Self.groupGenrePhrases(in: words))
        if let league = LiveTVSportsLeague.league(inGroups: [group]) { found.append(contentsOf: [Self.sport(of: league), Self.sports]) }

        let foldedGroup = IPTVChannelName.foldingSuperscripts(group)
        let groupPrefix: String
        let suffixText: String
        if let bar = foldedGroup.firstIndex(of: "|") {
            let candidate = foldedGroup[..<bar].trimmingCharacters(in: .whitespaces).uppercased()
            if candidate.count <= 8, candidate.allSatisfy({ $0.isLetter || $0.isNumber }) {
                groupPrefix = candidate
            } else {
                groupPrefix = ""
            }
            suffixText = String(foldedGroup[foldedGroup.index(after: bar)...])
        } else {
            groupPrefix = ""
            suffixText = foldedGroup
        }

        var countryCodes: [String] = []
        var regionSlots: [Int] = []
        let placed = LiveTVLineupPlace.groupPlacement(prefix: groupPrefix, suffix: suffixText, fullGroup: group)
        if let code = placed.country {
            countryCodes.append(code)
        } else if let regionID = placed.regionID, let slot = Self.regionSlotByLineupID[regionID] {
            regionSlots.append(slot)
        }

        var langSlots: [Int] = []
        let suffixFolded = suffixText.folding(options: [.diacriticInsensitive], locale: nil)
        for token in Self.groupTokens(suffixFolded) {
            if let slot = Self.groupLanguageTokens[token] {
                langSlots.append(slot)
            } else if token == "IT", countryCodes.contains("CH") {
                langSlots.append(Self.languageSlot["IT"]!)
            }
        }

        let trimmedLabel = suffixText.decomposedStringWithCompatibilityMapping.uppercased().trimmingCharacters(in: .whitespaces)
        let isLuxplay = trimmedLabel.contains("LUXPLAY")
        let isLoop = wordSet.contains("24/7")
            || isLuxplay
            || LiveTVChannelKind.showGroupLabels.contains { trimmedLabel.hasPrefix($0) }
            || Self.extraTwentyFourSevenGroupPrefixes.contains { trimmedLabel.hasPrefix($0) }
        let info = GroupTagInfo(
            slots: found, countryCodes: countryCodes, regionSlots: regionSlots, languageSlots: langSlots,
            isPPV: isPPV, isExplicitlyCountryless: placed.isExplicitlyCountryless, groupPrefix: groupPrefix,
            isLoopGroup: isLoop, isLuxplayGroup: isLuxplay
        )
        groupInfos[group] = info
        return info
    }

    static func genreIDs(forGuideCategory category: String) -> [String] {
        var found = Set<Int>()
        let folded = category.folding(options: [.diacriticInsensitive], locale: nil)
        for token in tokens(folded) {
            for slot in genreTokens[token] ?? [] where genreSlots.contains(slot) { found.insert(slot) }
        }
        return found.sorted().map { vocabulary[$0] }
    }

    static func guideGenreVotes(_ programs: [String: [LiveTVProgram]]) -> [String: [String]] {
        var memo: [String: [String]] = [:]
        var result: [String: [String]] = [:]
        for (channelID, listings) in programs {
            var votes: [String: Int] = [:]
            var counted = 0
            for program in listings {
                guard let categories = program.details?.categories, !categories.isEmpty else { continue }
                var genres = Set<String>()
                for category in categories {
                    if let known = memo[category] { genres.formUnion(known) } else {
                        let ids = genreIDs(forGuideCategory: category)
                        memo[category] = ids
                        genres.formUnion(ids)
                    }
                }
                guard !genres.isEmpty else { continue }
                counted += 1
                for genre in genres { votes[genre, default: 0] += 1 }
            }
            let winners = votes.filter { $0.value * 2 >= counted }.keys.sorted()
            if counted > 0, !winners.isEmpty { result[channelID] = winners }
        }
        return result
    }

    private static func sports(of channel: LiveTVChannel) -> [Int] {
        var found: [Int] = []
        if let league = LiveTVSportsEventParser.parse(channel.name, groups: channel.categories)?.league {
            found.append(contentsOf: [sport(of: league), sports])
        }
        guard channel.eventSlot != nil else { return found }
        let words = tokens(channel.name.folding(options: [.diacriticInsensitive], locale: nil))
        let wordSet = Set(words)
        let hasBasketballContext = wordSet.contains("BASKETBALL") || wordSet.contains("BASKET") || wordSet.contains("LNP")
            || channel.categories.contains { $0.uppercased().contains("LNP") || $0.uppercased().contains("BASKET") }
        for rule in eventSportRules {
            if rule.slot == football, hasBasketballContext { continue }
            let matchedWord = rule.words.contains(where: wordSet.contains)
            let matchedPhrase = rule.phrases.contains { phrase in Self.containsPhrase(phrase, in: words) }
            if matchedWord || matchedPhrase {
                found.append(contentsOf: [rule.slot, sports])
            }
        }
        return found
    }

    private static func containsPhrase(_ phrase: [String], in tokens: [String]) -> Bool {
        guard !phrase.isEmpty, tokens.count >= phrase.count else { return false }
        let limit = tokens.count - phrase.count
        for i in 0...limit where phrase.indices.allSatisfy({ tokens[i + $0] == phrase[$0] }) {
            return true
        }
        return false
    }

    private static func sport(of league: LiveTVSportsLeague) -> Int {
        switch league {
        case .mls, .uefaChampionsLeague, .uefaEuropaLeague: football
        case .nba, .wnba, .ncaab: basketball
        case .nfl, .cfl, .ncaaf: americanFootball
        case .nhl: iceHockey
        case .mlb: baseball
        case .wta: tennis
        }
    }

    private static let beinNonSportFollowers: Set<String> = [
        "CINEMA", "MOVIES", "MOVIE", "ACTION", "ANIME", "BOX", "SERIES", "DRAMA", "GOURMET", "OD", "KIDS", "DOCUMENTARY", "KDS"
    ]

    private static func networks(
        in tokens: [String], isPPVOrEvent: Bool, isShowLoop: Bool, namePrefixCountry: String?, resolvedCountries: [String]
    ) -> [Int] {
        var found: [Int] = []
        func match(_ token: String, at index: Int) {
            if token == "BEIN", index + 1 < tokens.count, beinNonSportFollowers.contains(tokens[index + 1]) { return }
            if token == "GLOBAL" {
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                guard !isPPVOrEvent, resolvedCountries.contains("CA") || next == "TV" || next == "NEWS" else { return }
            }
            if token == "SKY", isShowLoop { return }
            if token.hasPrefix("ITV"), namePrefixCountry == "IN" { return }
            for rule in networkRules[token] ?? [] where rule.matches(tokens, at: index) { found.append(rule.slot) }
            if token.hasPrefix("ITV") { found.append(itv) }
            if token.hasPrefix("CTV"), token.count > 3, token.dropFirst(3).allSatisfy(\.isNumber) { found.append(ctv) }
            if token.hasPrefix("ABC"), token.count > 3, token.dropFirst(3).allSatisfy(\.isNumber) { found.append(abc) }
            if token.hasPrefix("CANAL+LIVE") { found.append(canalPlus) }
            if token.hasPrefix("EUROSPORT") { found.append(eurosport) }
            if token.hasPrefix("SPORTSNET") { found.append(sportsnet) }
            if token.hasPrefix("ESPN") { found.append(espn) }
            if token.hasPrefix("PARAMOUNT") { found.append(paramountPlus) }
            if token.hasPrefix("DISCOVERY") { found.append(discovery) }
            if token.hasPrefix("BFM") { found.append(bfm) }
            if token.hasPrefix("LIGUE1") { found.append(ligue1Plus) }
        }
        for (index, token) in tokens.enumerated() {
            match(token, at: index)
            if token.contains("/"), token != "24/7" {
                for part in token.split(separator: "/") { match(String(part), at: index) }
            }
        }
        return found
    }

    private struct NetworkRule {
        let rest: [String]
        let slot: Int
        func matches(_ tokens: [String], at index: Int) -> Bool {
            guard index + rest.count < tokens.count else { return false }
            return rest.indices.allSatisfy { tokens[index + 1 + $0] == rest[$0] }
        }
    }

    private static let networkRules: [String: [NetworkRule]] = {
        var rules: [String: [NetworkRule]] = [:]
        func rule(_ title: String, _ phrase: String...) {
            rules[phrase[0], default: []].append(NetworkRule(rest: Array(phrase.dropFirst()), slot: slot(title)))
        }
        rule("Sky", "SKY"); rule("BBC", "BBC"); rule("Channel 4", "CHANNEL", "4"); rule("Now TV", "NOW", "TV")
        rule("TNT Sports", "TNT", "SPORTS"); rule("TNT Sports", "TNT", "SPORT")
        rule("Premier Sports", "PREMIER", "SPORTS"); rule("Premier Sports", "PREMIER", "SPORT")
        rule("National Geographic", "NAT", "GEO"); rule("National Geographic", "NATGEO")
        rule("National Geographic", "NATIONAL", "GEOGRAPHIC"); rule("Comedy Central", "COMEDY", "CENTRAL")
        rule("CBC", "CBC"); rule("CTV", "CTV"); rule("Global", "GLOBAL"); rule("TSN", "TSN"); rule("RDS", "RDS")
        rule("DAZN", "DAZN"); rule("beIN Sports", "BEIN"); rule("beIN Sports", "BEIN", "SPORTS")
        rule("Canal+", "CANAL+"); rule("Canal+", "CANAL", "PLUS")
        rule("TF1", "TF1"); rule("France TV", "FRANCE", "2"); rule("France TV", "FRANCE", "3")
        rule("France TV", "FRANCE", "4"); rule("France TV", "FRANCE", "5"); rule("France TV", "FRANCEINFO")
        rule("France TV", "FRANCE", "INFO"); rule("France TV", "FRANCE", "TV"); rule("M6", "M6")
        rule("Arte", "ARTE"); rule("RMC Sport", "RMC", "SPORT"); rule("RMC Sport", "RMC", "SPORTS")
        rule("BFM", "BFM"); rule("OCS", "OCS"); rule("CNews", "CNEWS"); rule("CNews", "C", "NEWS")
        rule("Ligue1+", "LIGUE1+"); rule("Ligue1+", "LIGUE", "1+")
        rule("L'Équipe", "L'EQUIPE"); rule("L'Équipe", "LEQUIPE")
        rule("HBO", "HBO"); rule("Disney", "DISNEY"); rule("Disney", "DISNEY+")
        rule("SuperSport", "SUPERSPORT"); rule("SuperSport", "SUPER", "SPORT")
        rule("CNN", "CNN"); rule("Fox", "FOX"); rule("NBC", "NBC"); rule("CBS", "CBS"); rule("ABC", "ABC"); rule("DStv", "DSTV")
        rule("Movistar+", "MOVISTAR"); rule("Movistar+", "MOVISTAR+"); rule("Movistar+", "M+")
        rule("Viaplay", "VIAPLAY"); rule("RTL", "RTL"); rule("RTL", "RTL+")
        rule("ARD", "ARD"); rule("ZDF", "ZDF"); rule("ORF", "ORF"); rule("RAI", "RAI"); rule("NPO", "NPO")
        rule("Polsat", "POLSAT"); rule("TVN", "TVN"); rule("TVP", "TVP"); rule("TVP", "TVP1"); rule("TVP", "TVP2"); rule("TVP", "TVP3")
        rule("Globo", "GLOBO")
        return rules
    }()

    private static let sports = slot("Sports"), football = slot("Football"), basketball = slot("Basketball")
    private static let americanFootball = slot("American Football"), iceHockey = slot("Ice Hockey"), baseball = slot("Baseball")
    private static let tennis = slot("Tennis"), rugby = slot("Rugby"), boxingMMA = slot("Boxing & MMA"), dartsSnooker = slot("Darts & Snooker")
    private static let formula1 = slot("Formula 1"), motorsport = slot("Motorsport")
    private static let news = slot("News"), movies = slot("Movies"), documentary = slot("Documentary"), music = slot("Music")
    private static let ultraHD = slot("4K"), twentyFourSeven = slot("24/7"), radio = slot("Radio")
    private static let payPerView = slot("Pay-per-view"), liveEvents = slot("Live Events")
    private static let arabic = slot("Arabic"), africa = slot("Africa"), asia = slot("Asia")
    private static let latinAmerica = slot("Latin America"), caribbean = slot("Caribbean"), balkans = slot("Balkans"), kurdistan = slot("Kurdistan")
    private static let itv = slot("ITV"), ctv = slot("CTV"), abc = slot("ABC"), canalPlus = slot("Canal+")
    private static let eurosport = slot("Eurosport"), sportsnet = slot("Sportsnet"), espn = slot("ESPN")
    private static let paramountPlus = slot("Paramount+"), discovery = slot("Discovery"), bfm = slot("BFM"), ligue1Plus = slot("Ligue1+")
    private static let kids = slot("Kids"), family = slot("Family"), comedy = slot("Comedy"), drama = slot("Drama")
    private static let food = slot("Food"), lifestyle = slot("Lifestyle"), nature = slot("Nature")

    private static let networkImpliedGenres: [Int: [Int]] = [
        slot("BFM"): [news], slot("CNews"): [news], slot("CNN"): [news],
        slot("OCS"): [movies], slot("Comedy Central"): [comedy],
        slot("Discovery"): [documentary], slot("National Geographic"): [documentary], slot("Arte"): [documentary],
        slot("ESPN"): [sports], slot("DAZN"): [sports], slot("TSN"): [sports], slot("Sportsnet"): [sports],
        slot("RDS"): [sports], slot("Eurosport"): [sports], slot("RMC Sport"): [sports], slot("TNT Sports"): [sports],
        slot("Premier Sports"): [sports], slot("SuperSport"): [sports], slot("beIN Sports"): [sports],
        slot("Ligue1+"): [sports, football], slot("L'Équipe"): [sports]
    ]

    private static let nameGenreTokens: [String: [Int]] = {
        var table: [String: [Int]] = [:]
        func add(_ words: [String], _ titles: String...) { for word in words { table[word, default: []] += titles.map(slot) } }
        add(["DISNEY", "DISNEY+"], "Kids", "Family")
        add(["GULLI", "TIJI", "PIWI", "PIWI+", "TELETOON", "TELETOON+", "NICKELODEON", "BOOMERANG", "YTV", "CARTOONITO",
             "BABYTV", "YOOPA", "TREEHOUSE", "CBEEBIES", "CBBC", "KIKA", "TOONAMI", "BOING", "TELEMAGINO"], "Kids")
        add(["NEWS", "FRANCEINFO", "EURONEWS", "BLOOMBERG", "CNBC", "MSNBC", "CP24", "RDI", "LCN", "LCI", "LCP",
             "I24", "I24NEWS", "CITYNEWS", "BNN", "CPAC"], "News")
        add(["MOVIES", "CINEMA", "FILMS", "CINE+", "STARZ", "SHOWTIME", "CINEMAX", "TCM", "HALLMARK",
             "MOVIETIME", "CRAVE", "CINEMANIA", "CINEPOP"], "Movies")
        add(["DOCUMENTARY", "DOCUMENTAIRE", "PLANETE", "PLANETE+", "HISTOIRE", "HISTORY", "HISTORIA",
             "USHUAIA", "SMITHSONIAN", "EXPLORA"], "Documentary")
        add(["MUSIC", "MUSIQUE", "STINGRAY", "VEVO", "MTV", "CSTAR", "MEZZO", "MELODY", "CMT", "VH1"], "Music")
        add(["HGTV", "DECASA"], "Lifestyle")
        add(["GUSTO", "COCINA"], "Food")
        add(["ADDIK", "NOVELAS"], "Drama")
        return table
    }()

    private static let nameSportsOnlyTokens: Set<String> = [
        "SPORT", "SPORTS", "DEPORTES", "SPORTOWE", "L'EQUIPE", "LEQUIPE", "EUROSPORT", "EUROSPORTS",
        "SPORTSNET", "RDS", "ESPN", "ESPN+", "DAZN", "LIGUE1+", "MYSPORTS", "FANATIZ"
    ]

    private static let groupSportsPackTokens: Set<String> = [
        "DAZN", "ESPN", "ESPN+", "SPORTSNET", "VIAPLAY", "STAN", "FLO", "FLSP", "FIFA", "FIFA+",
        "LIGUE1+", "L'EQUIPE", "LEQUIPE", "NFHS", "FANATIZ", "DYN", "STAIGE", "MATCHROOM", "EUROSPORTS", "MYSPORTS"
    ]

    private static func groupSportsPackPhrases(in tokens: [String]) -> Bool {
        guard tokens.count >= 2 else { return false }
        for i in 0..<(tokens.count - 1) {
            switch (tokens[i], tokens[i + 1]) {
            case ("CANAL+", "LIVE"), ("CANAL", "LIVE"), ("MAX", "PPV"), ("MARCH", "MADNESS"), ("M+", "VAMOS"),
                 ("NATIONAL", "LEAGUE"), ("PREMIER", "LEAGUE"), ("FA", "PLAYER"), ("SCOTTISH", "CUP"),
                 ("SUPER", "LEAGUE"), ("VOLLEY", "BALL"), ("LNP", "PASS"), ("ULTIMATE", "POOL"), ("LIGA", "CAMPEONES"):
                return true
            default: break
            }
        }
        return false
    }

    private static func groupGenrePhrases(in tokens: [String]) -> [Int] {
        guard tokens.count >= 2 else { return [] }
        var found: [Int] = []
        for i in 0..<(tokens.count - 1) {
            switch (tokens[i], tokens[i + 1]) {
            case ("HORSE", "RACING"): found.append(sports)
            case ("MC", "VIDEO"): found.append(music)
            case ("BOX", "OFFICE"): found.append(movies)
            case ("TRUE", "CRIME"): found.append(documentary)
            default: break
            }
        }
        return found
    }

    private static func nameGenrePhrases(in tokens: [String], isPPVOrEvent: Bool) -> [Int] {
        guard tokens.count >= 2 else { return [] }
        var found: [Int] = []
        for i in 0..<(tokens.count - 1) {
            switch (tokens[i], tokens[i + 1]) {
            case ("CARTOON", "NETWORK"), ("CANAL", "J"), ("BABY", "TV"), ("NICK", "JR"), ("FAMILY", "JR"), ("KNOWLEDGE", "KIDS"):
                found.append(kids)
            case ("DISNEY", "JR"):
                if !isPPVOrEvent { found.append(kids) }
            case ("FRANCE", "24"), ("FRANCE", "INFO"), ("PUBLIC", "SENAT"), ("AL", "JAZEERA"), ("WEATHER", "NETWORK"):
                found.append(news)
            case ("HOLLYWOOD", "SUITE"), ("SUPER", "CHANNEL"), ("BEIN", "CINEMA"), ("BEIN", "BOX"),
                 ("SILVER", "SCREEN"), ("SUPER", "ECRAN"), ("ACTION", "MAX"), ("FILMRISE", "MOVIES"), ("FILMRISE", "PELICULAS"):
                found.append(movies)
            case ("RMC", "DECOUVERTE"), ("RMC", "STORY"), ("BBC", "EARTH"), ("CRIME", "DISTRICT"),
                 ("TRAVEL", "CHANNEL"), ("COURT", "TV"), ("TRUE", "CRIME"), ("SCIENCE", "VIE"), ("TOUTE", "L'HISTOIRE"):
                found.append(documentary)
            case ("ANIMAL", "PLANET"), ("LOVE", "NATURE"), ("WILD", "TV"):
                found.append(nature)
            case ("FOOD", "NETWORK"), ("COOKING", "CHANNEL"):
                found.append(food)
            case ("13EME", "RUE"), ("SERIE", "CLUB"):
                found.append(drama)
            case ("NRJ", "HITS"), ("RFM", "TV"), ("TRACE", "URBAN"), ("TRACE", "LATINA"), ("TRACE", "CARIBBEAN"), ("TRACE", "VANILLA"):
                found.append(music)
            default: break
            }
        }
        return found
    }

    private static func nameSportPhrases(in tokens: [String], hasBasketballContext: Bool) -> [Int] {
        guard tokens.count >= 2 else { return [] }
        let tokenSet = Set(tokens)
        let basketballContext = hasBasketballContext || tokenSet.contains("BASKETBALL") || tokenSet.contains("BASKET") || tokenSet.contains("LNP")
        var found: [Int] = []
        for i in 0..<(tokens.count - 1) {
            switch (tokens[i], tokens[i + 1]) {
            case ("PREMIER", "LEAGUE"), ("CHAMPIONS", "LEAGUE"), ("EUROPA", "LEAGUE"), ("NATIONAL", "LEAGUE"),
                 ("FA", "CUP"), ("FA", "PLAYER"), ("SCOTTISH", "CUP"),
                 ("LA", "LIGA"), ("LIGA", "F"), ("LIGA", "CAMPEONES"), ("COPA", "REY"), ("LIGUE", "1"), ("LIGUE", "1+"),
                 ("LIVE", "FOOT"), ("CANAL+", "FOOT"):
                found.append(football)
            case ("SERIE", "A"), ("SERIE", "B"), ("SERIE", "C"):
                if !basketballContext { found.append(football) }
            case ("MARCH", "MADNESS"), ("LNP", "PASS"), ("LIGA", "ENDESA"):
                found.append(basketball)
            case ("TOP", "14"), ("PRO", "D2"), ("SIX", "NATIONS"):
                found.append(rugby)
            case ("SUPER", "LEAGUE"):
                let next = i + 2 < tokens.count ? tokens[i + 2] : nil
                if next != "BASKETBALL" && !basketballContext { found.append(rugby) }
            case ("FORMULA", "1"), ("FORMEL", "1"), ("FORMULE", "1"):
                found.append(formula1)
            default: break
            }
        }
        return found
    }

    private static let frenchCanadianTokens: Set<String> = [
        "FRENCH", "FRANCAIS", "FRANCAISE", "QUEBEC", "QUEBECOIS", "ICI", "TVA", "RDS", "NOOVO", "LCN", "TFO", "TV5",
        "VRAK", "YOOPA", "UNIS", "ADDIK", "CINEPOP", "EVASION", "FRISSON", "FRISSONS", "HISTORIA", "TELEMAGINO",
        "TELEQUEBEC", "ZESTE", "SAVOIR", "MATV", "TEMOIN", "VIE", "ARTV", "LUDIKIDS"
    ]

    private static func isFrenchCanadianChannel(tokens: [String], isEvent: Bool) -> Bool {
        if tokens == ["MAX"] || tokens == ["CA", "MAX"] { return true }
        for token in tokens {
            if frenchCanadianTokens.contains(token) { return true }
            if !isEvent, token == "FRANCE" { return true }
        }
        guard tokens.count >= 2 else { return false }
        for i in 0..<(tokens.count - 1) {
            switch (tokens[i], tokens[i + 1]) {
            case ("CANAL", "D"), ("CANAL", "VIE"), ("CANAL", "Z"), ("PRISE", "2"), ("SERIES", "PLUS"),
                 ("SUPER", "ECRAN"), ("TELE", "QUEBEC"), ("Z", "TELE"), ("AMI", "TELE"), ("ELLE", "FICTIONS"),
                 ("RADIO", "CANADA"), ("LA", "CHAINE"):
                return true
            default: break
            }
        }
        return false
    }

    private static let genreSlots: Set<Int> = Set(LiveTVFilterTagCatalog.tags(in: .genre).map { slot($0.title) })

    static let genreTokens: [String: [Int]] = {
        var table: [String: [Int]] = [:]
        func add(_ words: [String], _ titles: String...) { for word in words { table[word, default: []] += titles.map(slot) } }
        add(["SPORT", "SPORTS", "DEPORTE", "DEPORTES", "DESPORTO", "ESPORTE", "ESPORTES", "SPOR", "SPORTOWE", "EUROSPORTS", "MYSPORTS"], "Sports")
        add(["MOVIE", "MOVIES", "CINEMA", "CINE", "FILM", "FILMS", "FILME", "FILMES", "FILMOWE", "FILMLER", "FIMLER", "ESTRENOS",
             "PELICULA", "PELICULAS", "KINO", "SINEMA", "HORROR", "HORREUR", "THRILLER"], "Movies")
        add(["NEWS", "INFO", "INFOS", "INFORMATION", "INFORMATIONS", "INFORMACYJNE", "ACTUALITE", "ACTUALITES",
             "NOTICIAS", "NOTIZIE", "NACHRICHTEN", "NIEUWS", "HABER"], "News")
        add(["KIDS", "KID", "CARTOON", "CARTOONS", "CHILDREN", "CHILDRENS", "CHILDREN'S", "ANIMATION",
             "ENFANT", "ENFANTS", "JEUNESSE", "DESSIN", "DESSINS", "ANIME", "ANIMES", "MANGA", "MANGAS",
             "KINDER", "KINDEREN", "INFANTIL", "INFANTILES", "CRIANCAS", "NINOS", "BAMBINI", "RAGAZZI", "COCUK", "COCUKLAR", "DZIECI"], "Kids")
        add(["DISNEY"], "Kids", "Family")
        add(["FAMILY", "FAMILLE", "FAMILIA", "FAMILIE", "FAMIGLIA"], "Family")
        add(["DOCUMENTARY", "DOCUMENTARIES", "DOCU", "DOCS", "DOCUMENTAIRE", "DOCUMENTAIRES", "DECOUVERTE", "DECOUVERTES",
             "DOCUMENTAL", "DOCUMENTALES", "DOCUMENTARIO", "DOCUMENTARI", "DOCUMENTARIOS", "DOKUMENTALNE",
             "DOKU", "DOKUMENTATION", "BELGESEL"], "Documentary")
        add(["MUSIC", "MUSIQUE", "MUSICAL", "MUSICALE", "MUSICA", "MUSIK", "MUZIEK", "MUZIK", "MUZYCZNE", "MUZIKE", "SINGER"], "Music")
        add(["COMEDY", "COMEDIE", "HUMOUR", "COMEDIA", "COMMEDIA", "KOMODIE"], "Comedy")
        add(["DRAMA", "DRAME", "DIZILER", "CRIME"], "Drama")
        add(["REALITY", "TELEREALITE"], "Reality")
        add(["LIFESTYLE", "VIE", "RELAX"], "Lifestyle")
        add(["FOOD", "COOKING", "CUISINE", "COCINA", "CUCINA", "KOCHEN"], "Food")
        add(["NATURE", "ANIMALS", "WILDLIFE", "ANIMAUX", "ANIMALES", "ANIMALI", "TIERE"], "Nature")
        add(["HISTORY", "HISTOIRE", "HISTORIA", "STORIA", "GESCHICHTE"], "History")
        add(["RELIGION", "RELIGIOUS", "FAITH", "RELIGIEUX", "RELIGIONE", "CHRISTIAN", "CHRISTEM", "ISLAMIC", "QURAN"], "Religion")
        add(["ENTERTAINMENT", "GENERAL", "GENERALE", "GENERALISTE", "GENERALISTES", "GENERALISTAS", "DIVERTISSEMENT", "DIVERTISSEMENTS",
             "TNT", "TDT", "VERMAAK", "ALGEMEEN", "OGOLNOTEMATYCZNE", "VARIETE", "ENTRETENIMIENTO", "ENTRETENIMENTO",
             "UNTERHALTUNG", "INTRATTENIMENTO"], "Entertainment")
        return table
    }()

    private static let nameSportTokens: [String: [Int]] = {
        var table: [String: [Int]] = [:]
        func add(_ words: [String], _ title: String) { for word in words { table[word, default: []].append(slot(title)) } }
        add(["SOCCER", "FOOTBALL", "MLS", "UEFA", "UCL", "BUNDESLIGA", "LALIGA", "EPL", "EFL", "SPFL", "FIFA", "FIFA+",
             "CALCIO", "LIGUE1+", "RFEF", "SFL", "FOTBOLL", "FOTBALL", "FUSSBALL", "FOOT", "FOOT+"], "Football")
        add(["F1", "FORMULA1"], "Formula 1")
        add(["NASCAR", "INDYCAR", "MOTOGP", "MOTO2", "MOTO3", "SUPERBIKE", "RALLY", "SPEEDWAY", "MOTORSPORT", "MOTORSPORTS"], "Motorsport")
        add(["GOLF", "PGA"], "Golf")
        add(["TENNIS", "ATP", "WTA"], "Tennis")
        add(["CRICKET"], "Cricket")
        add(["RUGBY", "NRL", "SEVENS"], "Rugby")
        add(["NBA", "WNBA", "NCAAB", "BASKETBALL", "BASKET", "BALONCESTO", "EUROLEAGUE"], "Basketball")
        add(["NFL", "NCAAF", "CFL"], "American Football")
        add(["NHL", "HOCKEY", "WHL", "SHL", "AHL", "EISHOCKEY", "ISHOCKEY"], "Ice Hockey")
        add(["MLB", "MILB", "BASEBALL"], "Baseball")
        add(["BOXING", "UFC", "MMA", "WWE", "WRESTLING", "GRAPPLING", "JIU_JITSU", "BJJ", "BOXE", "BOXEO", "BKFC", "PFL", "BELLATOR"], "Boxing & MMA")
        add(["CYCLING", "CYCLISME", "CICLISMO"], "Cycling")
        add(["DARTS", "SNOOKER", "POOL", "BILLIARDS"], "Darts & Snooker")
        return table
    }()

    private static let eventSportRules: [(slot: Int, phrases: [[String]], words: [String])] = [
        (football, [["PREMIER", "LEAGUE"], ["LA", "LIGA"], ["SERIE", "A"], ["LIGUE", "1"],
                    ["CHAMPIONS", "LEAGUE"], ["EUROPA", "LEAGUE"], ["FA", "CUP"]],
         ["MLS", "BUNDESLIGA", "FOOTBALL", "SOCCER"]),
        (iceHockey, [], ["NHL", "HOCKEY", "HOCKEYALLSVENSKAN"]),
        (basketball, [], ["NBA", "BASKETBALL"]),
        (tennis, [], ["ATP", "WTA", "TENNIS"]),
        (slot("Formula 1"), [["FORMULA", "1"], ["GRAND", "PRIX"]], ["F1"]),
        (americanFootball, [["AMERICAN", "FOOTBALL"]], ["NFL"]),
        (slot("Rugby"), [], ["RUGBY"]),
        (slot("Cricket"), [], ["CRICKET"]),
        (slot("Golf"), [], ["PGA", "GOLF"]),
        (slot("Boxing & MMA"), [], ["UFC", "MMA", "BOXING"])
    ]

    private static let nonEnglishPrefixCountries: Set<String> = [
        "IN", "PK", "BD", "LK", "CN", "TW", "VN", "MY", "PH", "TH", "JP", "KR", "ID", "NP"
    ]

    private static let extraTwentyFourSevenGroupPrefixes: [String] = [
        "NETFLIX ORIGINAL", "HULU NETWORK", "APPLE TV+ SERIES", "PRIME VIDEO SERIES", "NETFLIX 4K"
    ]

    private static let nameLanguageOverrideTokens: [String: Int] = {
        var table: [String: Int] = [:]
        for w in ["TELEMUNDO", "UNIVISION", "UNIMAS", "ESTRELLATV", "GALAVISION", "ESPANOL", "NOTICIAS", "NOVELAS", "PELICULAS", "DEPORTES"] {
            table[w] = languageSlot["ES"]!
        }
        table["HINDI"] = languageSlot["HI"]!
        table["PUNJABI"] = languageSlot["PA"]!
        table["URDU"] = languageSlot["UR"]!
        table["TAMIL"] = languageSlot["TA"]!
        return table
    }()

    static let countryTitleByCode: [String: String] = [
        "GB": "United Kingdom", "IE": "Ireland", "US": "United States", "CA": "Canada", "AU": "Australia", "NZ": "New Zealand",
        "FR": "France", "DE": "Germany", "ES": "Spain", "IT": "Italy", "PT": "Portugal", "NL": "Netherlands", "BE": "Belgium",
        "CH": "Switzerland", "AT": "Austria", "SE": "Sweden", "NO": "Norway", "DK": "Denmark", "FI": "Finland", "PL": "Poland",
        "CZ": "Czech Republic", "HU": "Hungary", "RO": "Romania", "BG": "Bulgaria", "HR": "Croatia", "RS": "Serbia",
        "ME": "Montenegro", "AL": "Albania", "UA": "Ukraine", "RU": "Russia", "MT": "Malta", "TR": "Turkey", "GR": "Greece",
        "IR": "Iran", "IN": "India", "PK": "Pakistan", "MY": "Malaysia", "VN": "Vietnam", "CN": "China", "TW": "Taiwan",
        "BR": "Brazil", "MX": "Mexico", "AR": "Argentina", "PH": "Philippines", "IL": "Israel", "SA": "Saudi Arabia"
    ]
    static let countryCodes: [String: String] = {
        var table = Dictionary(uniqueKeysWithValues: countryTitleByCode.keys.map { ($0, $0) })
        for code in arabicRegion.union(africaRegion).union(latinAmericaRegion).union(balkansRegion) { table[code] = code }
        table["UK"] = "GB"
        return table
    }()
    private static let countryNames: [String: String] = {
        var table = Dictionary(uniqueKeysWithValues: countryTitleByCode.map { ($0.value.uppercased(), $0.key) })
        table["USA"] = "US"; table["UNITED STATES OF AMERICA"] = "US"; table["GREAT BRITAIN"] = "GB"; table["ENGLAND"] = "GB"
        table["UK"] = "GB"; table["UAE"] = "AE"
        return table
    }()
    private static let countrySlot: [String: Int] = Dictionary(uniqueKeysWithValues: countryTitleByCode.map { ($0.key, slot($0.value)) })
    static let arabicRegion: Set<String> = ["SA", "AE", "EG", "IQ", "JO", "KW", "LB", "LY", "MA", "OM", "QA", "SY", "TN", "YE", "BH", "DZ", "SD", "PS"]
    static let africaRegion: Set<String> = ["ZA", "NG", "KE", "GH", "ET", "UG", "TZ", "SN", "CI", "CM", "DZ", "MA", "TN", "EG", "SO", "ZW", "ZM", "AO", "MZ", "CV", "RW"]
    static let latinAmericaRegion: Set<String> = ["MX", "AR", "BR", "CO", "CL", "PE", "VE", "EC", "UY", "PY", "BO", "CR", "PA", "DO", "GT", "HN", "SV", "NI", "CU"]
    static let balkansRegion: Set<String> = ["AL", "BA", "BG", "HR", "XK", "MK", "ME", "RS", "SI"]

    private static let regionSlotByLineupID: [String: Int] = [
        "region.africa": africa, "region.arabic": arabic, "region.asia": asia,
        "region.latin-america": latinAmerica, "region.caribbean": caribbean,
        "region.balkans": balkans, "region.kurdistan": kurdistan
    ]

    private static let languageSlot: [String: Int] = {
        var table: [String: Int] = [:]
        let rows: [(String, [String])] = [
            ("English", ["EN", "ENG"]),
            ("Arabic", ["AR", "ARA"]),
            ("Spanish", ["ES", "SPA", "ESP", "ESPANOL", "CASTELLANO"]),
            ("German", ["DE", "DEU", "GER", "DEUTSCH"]),
            ("Turkish", ["TR", "TUR", "TURKCE"]),
            ("French", ["FR", "FRA", "FRE", "FRANCAIS"]),
            ("Dutch", ["NL", "NLD", "DUT", "NEDERLANDS", "FLEMISH", "VLAAMS"]),
            ("Italian", ["IT", "ITA", "ITALIANO"]),
            ("Portuguese", ["PT", "POR", "PORTUGUES"]),
            ("Polish", ["PL", "POL", "POLSKI"]),
            ("Greek", ["EL", "ELL", "GRE", "ELLINIKA"]),
            ("Russian", ["RU", "RUS"]),
            ("Persian", ["FA", "FAS", "PER", "FARSI"]),
            ("Hindi", ["HI", "HIN"]),
            ("Urdu", ["UR", "URD"]),
            ("Punjabi", ["PA", "PAN", "PANJABI"]),
            ("Tamil", ["TA", "TAM"]),
            ("Swedish", ["SV", "SWE", "SVENSKA"]),
            ("Danish", ["DA", "DAN", "DANSK"]),
            ("Norwegian", ["NO", "NB", "NN", "NOR", "NORSK"]),
            ("Finnish", ["FI", "FIN", "SUOMI"]),
            ("Hebrew", ["HE", "IW", "HEB"]),
            ("Albanian", ["SQ", "ALB", "SQI", "SHQIP"]),
            ("Czech", ["CS", "CZE", "CES", "CESKY"]),
            ("Serbian", ["SR", "SRP", "SRPSKI"]),
            ("Croatian", ["HR", "HRV", "HRVATSKI"]),
            ("Bulgarian", ["BG", "BUL"]),
            ("Romanian", ["RO", "RON", "RUM", "ROMANA"]),
            ("Hungarian", ["HU", "HUN", "MAGYAR"]),
            ("Kurdish", ["KU", "KUR"]),
            ("Filipino", ["TL", "FIL", "TGL", "TAGALOG"]),
            ("Ukrainian", ["UK", "UKR"])
        ]
        for (title, codes) in rows {
            let id = slot(title)
            table[title.uppercased()] = id
            for code in codes { table[code] = id }
        }
        return table
    }()

    private static let groupLanguageTokens: [String: Int] = {
        var table: [String: Int] = [:]
        let rows: [(String, [String])] = [
            ("English", ["ENGLISH", "EN", "ENG"]),
            ("Arabic", ["ARABIC", "ARAB", "AR", "ARA"]),
            ("Spanish", ["SPANISH", "ESPANOL", "LATIN", "LATINO", "LATINA", "CASTELLANO", "TELEMUNDO", "UNIVISION", "UNIMAS", "ES", "ESP", "SPA"]),
            ("German", ["GERMAN", "DEUTSCH", "DEUTSCHE", "DE", "DEU", "GER"]),
            ("Turkish", ["TURKISH", "TURKCE", "TR", "TUR"]),
            ("French", ["FRENCH", "FRANCAIS", "QUEBEC", "QUEBECOIS", "WALLONIE", "ROMAND", "ROMANDE", "FR", "FRA", "FRE"]),
            ("Dutch", ["DUTCH", "NEDERLANDS", "FLEMISH", "VLAAMS", "NL", "NLD", "DUT"]),
            ("Italian", ["ITALIAN", "ITALIANO", "ITA"]),
            ("Portuguese", ["PORTUGUESE", "PORTUGUES", "PT", "POR"]),
            ("Polish", ["POLISH", "POLSKI", "PL", "POL"]),
            ("Greek", ["GREEK", "HELLENIC", "ELLINIKA", "ELL", "GRE"]),
            ("Russian", ["RUSSIAN", "RUSSKIY", "RU", "RUS"]),
            ("Persian", ["PERSIAN", "FARSI", "FAS", "PER"]),
            ("Hindi", ["HINDI", "HIN"]),
            ("Urdu", ["URDU", "URD"]),
            ("Punjabi", ["PUNJABI", "PANJABI", "PAN"]),
            ("Tamil", ["TAMIL", "TAM"]),
            ("Swedish", ["SWEDISH", "SVENSKA", "SWE"]),
            ("Danish", ["DANISH", "DANSK", "DAN"]),
            ("Norwegian", ["NORWEGIAN", "NORSK", "NOR"]),
            ("Finnish", ["FINNISH", "SUOMI", "FIN"]),
            ("Hebrew", ["HEBREW", "HEB"]),
            ("Albanian", ["ALBANIAN", "SHQIP", "ALB"]),
            ("Czech", ["CZECH", "CESKY", "CZE"]),
            ("Serbian", ["SERBIAN", "SRPSKI", "SRP"]),
            ("Croatian", ["CROATIAN", "HRVATSKI", "HRV"]),
            ("Bulgarian", ["BULGARIAN", "BUL"]),
            ("Romanian", ["ROMANIAN", "ROMANA", "RON"]),
            ("Hungarian", ["HUNGARIAN", "MAGYAR", "HUN"]),
            ("Kurdish", ["KURDISH", "KURD", "KUR"]),
            ("Filipino", ["FILIPINO", "TAGALOG", "FIL"]),
            ("Ukrainian", ["UKRAINIAN", "UKR"])
        ]
        for (title, words) in rows {
            let id = slot(title)
            for word in words { table[word] = id }
        }
        return table
    }()

    private static let defaultLanguageSlotByCountry: [String: Int] = {
        var table: [String: Int] = [:]
        let rows: [(String, [String])] = [
            ("English", ["US", "GB", "AU", "NZ", "IE"]),
            ("French", ["FR", "MC"]),
            ("German", ["DE", "AT"]),
            ("Spanish", ["ES", "MX", "AR", "CO", "CL", "PE", "VE", "EC", "UY", "PY", "BO", "CR", "PA", "DO", "GT", "HN", "SV", "NI", "CU"]),
            ("Italian", ["IT"]),
            ("Portuguese", ["PT", "BR"]),
            ("Dutch", ["NL"]),
            ("Polish", ["PL"]),
            ("Turkish", ["TR"]),
            ("Greek", ["GR", "CY"]),
            ("Russian", ["RU"]),
            ("Persian", ["IR"]),
            ("Swedish", ["SE"]),
            ("Danish", ["DK"]),
            ("Norwegian", ["NO"]),
            ("Finnish", ["FI"]),
            ("Hebrew", ["IL"]),
            ("Albanian", ["AL"]),
            ("Czech", ["CZ"]),
            ("Serbian", ["RS", "ME"]),
            ("Croatian", ["HR"]),
            ("Bulgarian", ["BG"]),
            ("Romanian", ["RO"]),
            ("Hungarian", ["HU"]),
            ("Filipino", ["PH"]),
            ("Ukrainian", ["UA"])
        ]
        for (title, codes) in rows {
            let id = slot(title)
            for code in codes { table[code] = id }
        }
        return table
    }()

    static func tokens(_ text: String) -> [String] {
        var text = text
        let ascii: [String]? = text.withUTF8 { bytes -> [String]? in
            var result: [String] = []
            var word: [UInt8] = []
            word.reserveCapacity(16)
            func flush() {
                if !word.isEmpty { result.append(String(decoding: word, as: UTF8.self)); word.removeAll(keepingCapacity: true) }
            }
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"): word.append(byte - 32)
                case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "'"):
                    word.append(byte)
                case 0x80...: return nil
                default: flush()
                }
            }
            flush()
            return result
        }
        if let ascii { return ascii }
        var result: [String] = []
        var current = String.UnicodeScalarView()
        func flush() {
            if !current.isEmpty {
                result.append(String(current).uppercased())
                current = String.UnicodeScalarView()
            }
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil || scalar == "+" || scalar == "/" || scalar == "'" {
                current.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    private static func groupTokens(_ group: String) -> [String] {
        let folded = group.decomposedStringWithCompatibilityMapping.folding(options: [.diacriticInsensitive], locale: nil)
        var words: [String] = []
        for token in tokens(folded) {
            words.append(token)
            if token.contains("/"), token != "24/7" {
                words.append(contentsOf: token.split(separator: "/").map(String.init))
            }
            if token.hasSuffix("+"), token.count > 1 { words.append(String(token.dropLast())) }
        }
        return words
    }
}
