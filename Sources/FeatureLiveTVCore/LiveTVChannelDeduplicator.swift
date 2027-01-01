import CoreModels
import Foundation

public struct LiveTVDeduplicationOptions: Equatable, Sendable {
    public var isEnabled: Bool
    public var providerPriority: [String]

    public init(
        isEnabled: Bool = true,
        providerPriority: [String] = []
    ) {
        self.isEnabled = isEnabled
        self.providerPriority = LiveTVViewSettings.sanitizedProviderPriority(providerPriority)
    }
}

public enum LiveTVDeduplicationMatchReason: String, Codable, Equatable, Sendable {
    case unique
    case sharedStationID
    case canonicalNameAndPlace
    case showLoopTitle
}

public struct LiveTVLogicalChannel: Identifiable, Equatable, Sendable {
    public let id: String
    public let primary: LiveTVChannel
    public let backingChannels: [LiveTVChannel]
    public let matchReason: LiveTVDeduplicationMatchReason
    public let guideDonorChannelID: String?
    public let programs: [LiveTVProgram]
    public let mergedCategories: [String]
    public let mergedLogoURL: URL?
    public let sourceIDs: [String]

    public var alternates: [LiveTVChannel] { Array(backingChannels.dropFirst()) }
    public var isMultiProvider: Bool {
        Set(backingChannels.map { $0.configuredSourceID ?? $0.source.rawValue }).count > 1
    }
    public var isCollapsed: Bool { backingChannels.count > 1 }
    public var allChannelIDs: Set<String> { Set(backingChannels.map(\.id)) }

    public var presentedChannel: LiveTVChannel {
        guard isCollapsed else { return primary }
        let bestGuideLogo = primary.guideLogoURL ?? backingChannels.compactMap(\.guideLogoURL).first
        let numbered = backingChannels.min { $0.number < $1.number } ?? primary
        let bestLogo = primary.logoURL ?? backingChannels.compactMap(\.logoURL).first
        let bestCountry = primary.country ?? backingChannels.compactMap(\.country).first
        let bestLanguage = primary.language ?? backingChannels.compactMap(\.language).first
        let bestGuideID = primary.guideID ?? backingChannels.compactMap(\.guideID).first
        let bestGuideName = primary.guideName ?? backingChannels.compactMap(\.guideName).first
        return LiveTVChannel(
            id: primary.id,
            number: numbered.number,
            name: primary.name,
            category: mergedCategories.first ?? primary.category,
            symbol: primary.symbol,
            accent: primary.accent,
            source: primary.source,
            tagline: primary.tagline,
            logoURL: bestLogo,
            streamURL: primary.streamURL,
            logoNeedsDarkBackground: primary.logoNeedsDarkBackground,
            guideID: bestGuideID,
            guideName: bestGuideName,
            httpHeaders: primary.httpHeaders,
            playlistSourceID: primary.playlistSourceID,
            language: bestLanguage,
            country: bestCountry,
            groups: mergedCategories.isEmpty ? primary.groups : mergedCategories,
            plozzChannelMood: primary.plozzChannelMood,
            tags: primary.tags,
            eventSlot: primary.eventSlot,
            guideLogoURL: bestGuideLogo,
            loopTitle: primary.loopTitle,
            replayAvailability: primary.replayAvailability,
            providerNumber: numbered.providerNumber,
            isAdult: primary.isAdult || backingChannels.contains(where: \.isAdult)
        )
    }
}

public struct LiveTVChannelDeduplicationNearMiss: Codable, Equatable, Sendable {
    public let baseName: String
    public let leftSource: String
    public let leftName: String
    public let rightSource: String
    public let rightName: String
    public let reason: String

    public init(
        baseName: String, leftSource: String, leftName: String,
        rightSource: String, rightName: String, reason: String
    ) {
        self.baseName = baseName
        self.leftSource = leftSource
        self.leftName = leftName
        self.rightSource = rightSource
        self.rightName = rightName
        self.reason = reason
    }
}

public struct LiveTVChannelDeduplicationResult: Sendable {
    public let logicalChannels: [LiveTVLogicalChannel]
    public let nearMisses: [LiveTVChannelDeduplicationNearMiss]
    public let rawCount: Int
    public let epgUpliftedCount: Int
}

public enum LiveTVChannelDeduplicator {
    public static func deduplicate(
        channels: [LiveTVChannel],
        options: LiveTVDeduplicationOptions = LiveTVDeduplicationOptions(),
        programsByChannelID: [String: [LiveTVProgram]] = [:],
        resolvedStationByChannelID: [String: String] = [:],
        measuredQuality: LiveChannelMeasuredQualityStore? = nil,
        unhealthyChannelIDs: Set<String> = [],
        now: Date = Date(),
        collectNearMisses: Bool = false
    ) -> LiveTVChannelDeduplicationResult {
        guard options.isEnabled, !channels.isEmpty else {
            let unmerged = channels.map { channel -> LiveTVLogicalChannel in
                let sourceID = channel.configuredSourceID ?? channel.source.rawValue
                let programs = programsByChannelID[channel.id] ?? []
                return LiveTVLogicalChannel(
                    id: channel.id,
                    primary: channel,
                    backingChannels: [channel],
                    matchReason: .unique,
                    guideDonorChannelID: programs.isEmpty ? nil : channel.id,
                    programs: programs,
                    mergedCategories: channel.categories,
                    mergedLogoURL: channel.guideLogoURL ?? channel.logoURL,
                    sourceIDs: [sourceID]
                )
            }
            return LiveTVChannelDeduplicationResult(
                logicalChannels: unmerged,
                nearMisses: [],
                rawCount: channels.count,
                epgUpliftedCount: 0
            )
        }

        var classifier = LiveTVLineupClassifier()
        var labels = LiveTVChannelLabelParser(channels: channels)
        var descriptors = channels.map { channel in
            ChannelDescriptor(
                channel: channel,
                reading: labels.read(channel),
                resolvedStationID: resolvedStationByChannelID[channel.id],
                classifier: &classifier
            )
        }
        stripPoisonedProviderStationIDs(&descriptors)
        markForeignGuideIDs(&descriptors)
        markForeignCities(&descriptors)
        markNamesOfSeveralPlaces(&descriptors)
        let groups = provenGroups(descriptors)

        let priorityRank = Dictionary(
            uniqueKeysWithValues: options.providerPriority.enumerated().map { ($0.element, $0.offset) }
        )

        var logicalChannels: [LiveTVLogicalChannel] = []
        logicalChannels.reserveCapacity(groups.count)
        var epgUpliftedCount = 0
        var usedIDs = Set<String>()

        for group in groups {
            let items = group.map { descriptors[$0] }
            let ranked = items.sorted { lhs, rhs in
                channelPrecedes(
                    lhs, rhs,
                    priorityRank: priorityRank,
                    programsByChannelID: programsByChannelID,
                    measuredQuality: measuredQuality,
                    unhealthyChannelIDs: unhealthyChannelIDs,
                    now: now
                )
            }
            let backing = ranked.map(\.channel)
            let primary = backing[0]
            let guidePick = pickGuideDonor(
                from: ranked,
                programsByChannelID: programsByChannelID,
                priorityRank: priorityRank,
                now: now
            )
            if let donor = guidePick.donorID, donor != primary.id,
               (programsByChannelID[primary.id] ?? []).isEmpty {
                epgUpliftedCount += 1
            }

            let reason: LiveTVDeduplicationMatchReason
            if backing.count == 1 {
                reason = .unique
            } else if items.allSatisfy({ $0.kind == .showLoop }) {
                reason = .showLoopTitle
            } else if Set(items.compactMap(\.stationMergeKey)).count == 1, items.allSatisfy({ $0.stationMergeKey != nil }) {
                reason = .sharedStationID
            } else {
                reason = .canonicalNameAndPlace
            }

            var seenCategories = Set<String>()
            var mergedCategories: [String] = []
            for channel in backing {
                for category in channel.categories where seenCategories.insert(category).inserted {
                    mergedCategories.append(category)
                }
            }

            var seenSources = Set<String>()
            var sourceIDs: [String] = []
            for channel in backing {
                let sourceID = channel.configuredSourceID ?? channel.source.rawValue
                if seenSources.insert(sourceID).inserted { sourceIDs.append(sourceID) }
            }

            let mergedLogoURL = backing.compactMap { $0.guideLogoURL ?? $0.logoURL }.first
            var logicalID = canonicalLogicalID(for: items, primary: primary)
            if !usedIDs.insert(logicalID).inserted {
                logicalID += "|" + (backing.map(\.id).min() ?? primary.id)
                usedIDs.insert(logicalID)
            }

            logicalChannels.append(LiveTVLogicalChannel(
                id: logicalID,
                primary: primary,
                backingChannels: backing,
                matchReason: reason,
                guideDonorChannelID: guidePick.donorID,
                programs: guidePick.programs,
                mergedCategories: mergedCategories,
                mergedLogoURL: mergedLogoURL,
                sourceIDs: sourceIDs
            ))
        }

        let nearMisses = collectNearMisses ? computeNearMisses(descriptors: descriptors, groups: groups) : []
        return LiveTVChannelDeduplicationResult(
            logicalChannels: logicalChannels,
            nearMisses: nearMisses,
            rawCount: channels.count,
            epgUpliftedCount: epgUpliftedCount
        )
    }

    private static func markNamesOfSeveralPlaces(_ descriptors: inout [ChannelDescriptor]) {
        func key(_ item: ChannelDescriptor, _ tokens: some Sequence<String>) -> String { "\(item.country ?? "?")|\(tokens.joined())" }
        var placesByName: [String: Set<String>] = [:]
        for item in descriptors where item.isMergeable && item.kind != .showLoop && !item.places.isEmpty {
            let placeWords = Set(item.places.flatMap { folded($0).split { !$0.isLetter && !$0.isNumber }.map(String.init) })
            let name = item.semanticTokens.prefix { !placeWords.contains($0) }
            guard !name.isEmpty, item.semanticTokens.dropFirst(name.count).allSatisfy(placeWords.contains) else { continue }
            guard !placeWords.isSubset(of: LiveTVGazetteer.feedWords) else { continue }
            placesByName[key(item, name), default: []].insert(item.places.joined(separator: "|"))
        }
        for index in descriptors.indices {
            let item = descriptors[index]
            guard let identity = item.canonicalMergeKey, item.identity == identity, item.places.isEmpty,
                  placesByName[key(item, item.semanticTokens)].map({ $0.count > 1 }) == true else { continue }
            descriptors[index].identity = item.stationStem.map { "\(identity)|\($0)" }
        }
    }

    private static func provenGroups(_ descriptors: [ChannelDescriptor]) -> [[Int]] {
        var byIdentity: [String: [Int]] = [:]
        var groups: [[Int]] = []
        for index in descriptors.indices {
            if let identity = descriptors[index].identity, descriptors[index].namesOther == nil { byIdentity[identity, default: []].append(index) }
            else { groups.append([index]) }
        }
        for members in byIdentity.values {
            func statedID(_ item: ChannelDescriptor) -> String? {
                guard item.callSignMergeKey == nil, let stem = item.stationStem else { return nil }
                return spellsName(stem, of: item) ? "" : stem
            }
            let ids = members.map { statedID(descriptors[$0]) }
            let isDisputed = Set(ids.compactMap { $0 }).count > 1 && Set(members.compactMap { descriptors[$0].stationStem }).count > 1
            var candidates: [String: [Int]] = [:]
            for (index, id) in zip(members, ids) {
                if !isDisputed { candidates["", default: []].append(index) }
                else if let id { candidates[id, default: []].append(index) }
                else { groups.append([index]) }
            }
            for rows in candidates.values {
                var places: [String: Int] = [:]
                var slots: [[Int]] = []
                let ordered = rows.sorted {
                    let (lhs, rhs) = (descriptors[$0], descriptors[$1])
                    return (lhs.isBackup ? 1 : 0, lhs.channel.number, lhs.channel.id) < (rhs.isBackup ? 1 : 0, rhs.channel.number, rhs.channel.id)
                }
                for index in ordered {
                    let place = places[descriptors[index].sourceKey, default: 0]
                    places[descriptors[index].sourceKey] = place + 1
                    if place < slots.count { slots[place].append(index) } else { slots.append([index]) }
                }
                groups += slots.map { $0.sorted() }
            }
        }
        return groups.sorted { ($0.first ?? 0) < ($1.first ?? 0) }
    }

    private struct ChannelDescriptor {
        let channel: LiveTVChannel
        let sourceKey: String
        let kind: LiveTVChannelKind
        let isAdult: Bool
        var country: String?
        let countryIsFromStationID: Bool
        let filing: Filing?
        var language: String?
        let unexplainedNotes: Set<String>
        let cleanedName: String
        let normalizedBaseName: String
        let semanticTokens: [String]
        let numericTokens: [String]
        let slashVariants: [[String]]
        let words: [String]
        let callSign: String?
        var places: [String]
        var feedQualifiers: Set<String>
        let plusShift: String?
        var stationStem: String?
        var namesOther: String?
        var stationMergeKey: String?
        var canonicalMergeKey: String?
        var callSignMergeKey: String?
        var loopMergeKey: String?
        var identity: String?
        var compactName = ""
        var market: (network: String, number: String?, city: String)?
        let parsedTags: [IPTVChannelTag]
        let isBackup: Bool
        let isMergeable: Bool

        init(
            channel: LiveTVChannel,
            reading: LiveTVChannelLabelParser.Reading,
            resolvedStationID: String?,
            classifier: inout LiveTVLineupClassifier
        ) {
            self.channel = channel
            self.sourceKey = channel.configuredSourceID ?? channel.source.rawValue
            let groups = channel.categories

            let placement = classifier.placement(of: channel)
            let placementRule = classifier.lastRule
            self.isAdult = (placement == .adult)

            let rawKind = LiveTVChannelKind.classify(name: channel.name, groups: groups)
            let hasEventSlot = channel.eventSlot != nil || rawKind == .event
            if channel.symbol == "radio" || rawKind == .radio {
                self.kind = .radio
            } else if channel.isSectionMarker || rawKind == .sectionMarker {
                self.kind = .sectionMarker
            } else if hasEventSlot {
                self.kind = .event
            } else if channel.loopTitle != nil || rawKind == .showLoop {
                self.kind = .showLoop
            } else {
                self.kind = rawKind
            }

            let split = IPTVChannelName.split(channel.name, groups: groups)
            var tags = channel.tags
            for tag in split.tags where !tags.contains(tag) { tags.append(tag) }
            self.parsedTags = tags
            self.isBackup = tags.contains(.backup)
                || channel.name.range(of: #"(?i)(?:^|[\s(\[])(?:bk|backup)(?:$|[\s)\]])"#, options: .regularExpression) != nil

            let facts = LiveTVGuideStationIndex.RowFacts(name: reading.name, groups: groups)
            self.cleanedName = facts.cleaned
            self.words = facts.words

            let effectiveStationID = resolvedStationID ?? channel.guideID
            let stationCountry = effectiveStationID.flatMap(LiveTVChannelDeduplicator.stationCountryCode(in:))

            let labelledCountry = channel.country == nil
                ? LiveTVLineupPlace.statedCountry(of: channel, tags: split.tags, classifier: &classifier) : nil
            let listedCountry: String? = {
                if let labelledCountry { return labelledCountry == "UK" ? "GB" : labelledCountry }
                if case .country(let code) = placement, !placementRule.hasPrefix("name-prefix") { return code }
                if let country = reading.country { return country }
                if case .country(let code) = placement { return code }
                if let tagCountry = tags.compactMap(\.country).first { return tagCountry == "UK" ? "GB" : tagCountry }
                return nil
            }()
            let resolvedCountry = listedCountry ?? stationCountry
            self.countryIsFromStationID = listedCountry == nil && stationCountry != nil
            self.filing = LiveTVChannelDeduplicator.filing(of: groups, isPlaced: listedCountry != nil)
            self.country = resolvedCountry

            let resolvedLanguage: String? = {
                if let lang = reading.language ?? facts.language { return lang.uppercased() }
                if let lang = tags.compactMap(\.language).first { return lang.uppercased() }
                if let lang = LiveTVRegionMetadata.singleLanguageCode(channel.languages) { return lang.uppercased() }
                for group in groups {
                    if let groupLang = IPTVChannelName.split(group).tags.compactMap(\.language).first {
                        return groupLang.uppercased()
                    }
                    let upper = group.uppercased()
                    if upper.contains(" FR") || upper.hasSuffix("|FR") || upper.contains("FRENCH") || upper.contains("QUEBEC") {
                        return "FR"
                    }
                }
                return nil
            }()
            self.language = resolvedLanguage
            self.unexplainedNotes = LiveTVChannelDeduplicator.unexplainedNotes(
                in: channel.name, country: resolvedCountry,
                language: tags.lazy.compactMap(\.language).first?.uppercased()
                    ?? resolvedCountry.flatMap(LiveTVChannelDeduplicator.defaultLanguage(forCountry:)))

            let marketAffiliate = LiveTVMarketAffiliate(channel.name)
            let licensesCallSigns = resolvedCountry == nil || resolvedCountry == "US" || resolvedCountry == "CA"
            let bracketed = channel.name.range(of: #"(?<=[(\[])[KW][A-Z]{3}(?=[)\]])"#, options: .regularExpression).map { String(channel.name[$0]) }
            self.callSign = !licensesCallSigns ? nil : marketAffiliate?.sign.uppercased()
                ?? bracketed
                ?? facts.callSign?.full.uppercased()
                ?? LiveTVChannelDeduplicator.explicitCallSign(in: channel.name)
            self.places = LiveTVChannelRegion.places(name: IPTVChannelName.split(reading.name).name, groups: groups, country: resolvedCountry)
            self.feedQualifiers = LiveTVChannelDeduplicator.feedQualifiers(
                in: reading.name, stationID: effectiveStationID, isAffiliate: self.callSign != nil)
                .union(LiveTVChannelDeduplicator.exportFeeds(in: reading.name, country: resolvedCountry))
                .union(LiveTVChannelDeduplicator.groupShifts(in: groups))
            self.plusShift = LiveTVChannelDeduplicator.plusShift(in: channel.name, stationID: effectiveStationID)

            let normalized = LiveTVChannelDeduplicator.normalizeBaseName(
                self.plusShift == nil ? facts.cleaned : LiveTVChannelDeduplicator.removingShift(facts.cleaned), country: resolvedCountry)
                .nonEmpty ?? LiveTVChannelDeduplicator.normalizeBaseName(reading.name, country: resolvedCountry)
            self.normalizedBaseName = normalized
            let tokenInfo = LiveTVChannelDeduplicator.semanticTokenInfo(
                cleaned: facts.cleaned,
                normalizedBaseName: normalized,
                country: resolvedCountry
            )
            self.semanticTokens = tokenInfo.tokens
            self.numericTokens = tokenInfo.numbers
            self.slashVariants = tokenInfo.slashVariants

            let stem = effectiveStationID.flatMap(LiveTVChannelDeduplicator.canonicalStationStem(of:))
            self.stationStem = stem

            let canMerge = channel.source != .plozz
                && self.kind != .sectionMarker
                && self.kind != .event
                && self.kind != .radio
                && (self.kind == .showLoop || !LiveTVChannelDeduplicator.isScheduledSlot(channel.name))
            self.isMergeable = canMerge

            guard canMerge else {
                self.stationMergeKey = nil
                self.canonicalMergeKey = nil
                self.loopMergeKey = nil
                return
            }

            self.canonicalMergeKey = nil
            self.loopMergeKey = nil
            let name: String
            let feedToken: String
            if self.kind == .showLoop {
                self.stationMergeKey = nil
                self.stationStem = nil
                guard let title = LiveTVChannelKind.showLoopTitle(name: reading.name, groups: groups, includingActors: true)
                    ?? channel.loopTitle ?? reading.name.nonEmpty else { return }
                let parts = LiveTVChannelDeduplicator.loopTitleParts(title)
                guard !parts.key.isEmpty else { return }
                name = parts.key
                feedToken = parts.year ?? ""
            } else {
                name = LiveTVChannelDeduplicator.compactIdentity(of: normalized)
                let feed = self.feedQualifiers.sorted().joined(separator: ",")
                let shift = self.plusShift ?? ""
                feedToken = "\(self.places.map { $0.lowercased() }.joined(separator: "-"))|\(self.places.isEmpty ? self.callSign ?? "" : "")|\(shift)|\(feed)"
                if let stem, !stem.isEmpty {
                    self.stationMergeKey = "station|\(resolvedCountry ?? stationCountry ?? "")|\(stem)|\(shift)|\(feed)"
                } else {
                    self.stationMergeKey = nil
                }
            }
            self.compactName = name
            let language = resolvedLanguage ?? resolvedCountry.flatMap(LiveTVChannelDeduplicator.defaultLanguage(forCountry:)) ?? "?"
            let region = self.filing.map { filing in
                let label = LiveTVChannelLabelParser.leadingSegment(of: channel.name)?.label ?? tags.compactMap(\.package).first ?? ""
                return "\(filing)|\(IPTVChannelName.foldingSuperscripts(label).uppercased())"
            }
            let place = [resolvedCountry ?? region ?? "", language, self.isAdult ? "adult" : "",
                         self.unexplainedNotes.sorted().joined(separator: ","),
                         listedCountry == nil ? self.filing.map { "\($0)" } ?? "" : ""].joined(separator: "|")
            let isPlaced = resolvedCountry != nil || region != nil
            let guideID = stem?.nonEmpty ?? effectiveStationID?.trimmingCharacters(in: .whitespaces).lowercased().nonEmpty
            guard self.kind != .showLoop else {
                let key = "loop|\(place)|\(name)|\(feedToken)"
                self.loopMergeKey = isPlaced ? key : nil
                self.identity = isPlaced ? key : guideID.map { "\(key)|\($0)" }
                return
            }
            if !name.isEmpty {
                let key = "name|\(place)|\(name)|\(feedToken)"
                if isPlaced, !self.isGenericName, !self.isAnyLocalStation {
                    self.canonicalMergeKey = key
                    self.identity = key
                } else {
                    self.identity = guideID.map { "\(key)|\($0)" }
                }
            }

            if resolvedCountry == "US", self.plusShift == nil {
                self.market = LiveTVChannelDeduplicator.market(normalized: normalized, callSign: self.callSign)
            }

            if resolvedCountry != nil, let callSign = self.callSign, let network = tokenInfo.tokens.first(where: { LiveTVCallSignData.networks[$0] != nil }) ?? tokenInfo.tokens.first,
               LiveTVChannelDeduplicator.isCorroborated(callSign: callSign, network: network, in: channel.name) {
                let key = ["call", place, callSign, network, self.dialNumber ?? "", self.plusShift ?? "",
                           self.feedQualifiers.sorted().joined(separator: ","),
                           LiveTVChannelDeduplicator.wordsBeside(callSign, network: network, in: normalized)].joined(separator: "|")
                self.callSignMergeKey = key
                self.identity = key
            }
        }

        var dialNumber: String? {
            guard let network = semanticTokens.firstIndex(where: { LiveTVCallSignData.networks[$0] != nil }) else { return numericTokens.first }
            let next = network + 1
            return next < semanticTokens.count && semanticTokens[next].allSatisfy(\.isNumber) ? semanticTokens[next] : nil
        }

        var isAnyLocalStation: Bool {
            guard callSign == nil, places.isEmpty, country == "US", let network = semanticTokens.first else { return false }
            return LiveTVCallSignData.networks[network] != nil && semanticTokens.dropFirst().allSatisfy { $0.allSatisfy(\.isNumber) }
        }

        var isGenericName: Bool {
            semanticTokens.allSatisfy { token in
                token.allSatisfy(\.isNumber) || LiveTVChannelDeduplicator.genericOnlyNames.contains(token)
                    || LiveTVChannelDeduplicator.genericOnlyNames.contains(token + "s")
            }
        }
    }

    private enum Filing: Equatable {
        case region(String)
        case unknown(String)
    }

    private static func filing(of groups: [String], isPlaced: Bool) -> Filing? {
        for group in groups {
            guard let segment = LiveTVChannelLabelParser.leadingSegment(of: IPTVChannelName.foldingSuperscripts(group)) else { continue }
            let label = segment.label.trimmingCharacters(in: .whitespaces).uppercased()
            if let region = LiveTVLineupPlace.region(forPrefix: label)
                ?? LiveTVLineupPlace.regions.first(where: { $0.title.uppercased() == label }) { return .region(region.id) }
            let word = label.lowercased()
            if !isPlaced, (2...7).contains(label.count), label.allSatisfy(\.isLetter),
               !qualityWords.contains(word), !genericOnlyNames.contains(word), !genericOnlyNames.contains(word + "s"),
               LiveTVChannelTagging.genreTokens[label] == nil, LiveTVChannelLabelParser.place(in: label) == nil {
                return .unknown(label)
            }
        }
        return nil
    }

    private static func markForeignGuideIDs(_ descriptors: inout [ChannelDescriptor]) {
        func key(_ item: ChannelDescriptor, _ name: String) -> String { "\(item.sourceKey)|\(item.country ?? "?")|\(name.filter { $0 != "s" })" }
        var names: [String: [String]] = [:]
        for item in descriptors where item.isMergeable && item.kind == .linear && !item.semanticTokens.isEmpty {
            let name = key(item, item.semanticTokens.joined())
            if names[name].map({ item.semanticTokens.lexicographicallyPrecedes($0) }) ?? true { names[name] = item.semanticTokens }
        }
        var writtenByStem: [String: String] = [:]
        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable, item.kind == .linear, let stem = item.stationStem else { continue }
            let written = writtenByStem[stem] ?? extractSemanticTokens(from: stem).tokens.joined()
            writtenByStem[stem] = written
            guard written.count >= 3, let owner = names[key(item, written)], !Set(owner).isSubset(of: item.semanticTokens),
                  !Set(item.semanticTokens).isSubset(of: owner), !spellsName(stem, of: item),
                  owner.count != item.semanticTokens.count || !zip(owner, item.semanticTokens).allSatisfy(tokensRoughlyMatch)
            else { continue }
            descriptors[index].namesOther = written
        }
    }

    private static let stationPair = try? NSRegularExpression(pattern: #"\b([KW][A-Z]{2,3})\s*/\s*([KW][A-Z]{2,3})\b"#)

    private static func markForeignCities(_ descriptors: inout [ChannelDescriptor]) {
        func base(_ sign: String) -> String { String(sign.uppercased().prefix(4)) }
        var signsByCity: [String: [String: Int]] = [:]
        for item in descriptors where item.isMergeable {
            guard let market = item.market, let sign = item.callSign else { continue }
            signsByCity["\(item.sourceKey)|\(market.network)|\(market.city)", default: [:]][base(sign), default: 0] += 1
        }
        for index in descriptors.indices where descriptors[index].isMergeable && descriptors[index].namesOther == nil {
            let item = descriptors[index]
            guard item.callSign != nil else { continue }
            let name = item.channel.name
            if name.contains("/"), let match = stationPair?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)),
               let left = Range(match.range(at: 1), in: name), let right = Range(match.range(at: 2), in: name), name[left] != name[right] {
                descriptors[index].namesOther = [String(name[left]), String(name[right])].sorted().joined(separator: "/")
                continue
            }
            guard let market = item.market, let sign = item.callSign,
                  let signs = signsByCity["\(item.sourceKey)|\(market.network)|\(market.city)"], signs[base(sign)] == 1,
                  let owner = signs.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), owner.value >= 2, owner.key != base(sign) else { continue }
            descriptors[index].namesOther = "\(market.network)|\(market.city)"
        }
    }

    private static func isCorroborated(callSign: String, network: String, in name: String) -> Bool {
        let sign = callSign.lowercased()
        guard network != sign else { return false }
        if LiveTVCallSignData.networks[network] != nil { return true }
        let escaped = NSRegularExpression.escapedPattern(for: String(sign.prefix(4)))
        return name.lowercased().range(
            of: "[(\\[]\\s*\(escaped)|\(escaped)-?(?:tv|dt|cd|ld|lp)\\d?(?![a-z0-9])", options: .regularExpression) != nil
    }

    private static func spellsName(_ stem: String, of item: ChannelDescriptor) -> Bool {
        func tokens(_ text: String) -> [String] { extractSemanticTokens(from: text).tokens }
        func fold(_ text: String) -> String {
            text.replacingOccurrences(of: #"(?<=[a-z]{3})s(?=\d|$)"#, with: "", options: .regularExpression)
        }
        let name = fold(item.semanticTokens.joined().filter { $0.isLetter || $0.isNumber })
        let written = fold(tokens(stem).joined())
        guard name.count >= 3 else { return written == name }
        guard let range = written.range(of: name) else { return false }
        let extra = written.replacingCharacters(in: range, with: "")
        return extra.isEmpty || semanticFillerTokens.contains(extra) || placeholderStationStems.contains(extra)
    }

    private struct StationBucketKey: Hashable {
        let sourceKey: String
        let stationStem: String
    }

    private static func stripPoisonedProviderStationIDs(_ descriptors: inout [ChannelDescriptor]) {
        var buckets: [StationBucketKey: [Int]] = [:]
        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable, item.kind != .showLoop, let stem = item.stationStem else { continue }
            buckets[StationBucketKey(sourceKey: item.sourceKey, stationStem: stem), default: []].append(index)
        }
        for (_, rows) in buckets where rows.count >= 3 {
            let indices = rows.sorted { descriptors[$0].semanticTokens.lexicographicallyPrecedes(descriptors[$1].semanticTokens) }
            var representatives: [Int] = []
            var seenTokens = Set<[String]>()
            var poisoned = false
            for idx in indices {
                guard seenTokens.insert(descriptors[idx].semanticTokens).inserted else { continue }
                if !representatives.contains(where: { namesCompatible(descriptors[$0], descriptors[idx]) }) {
                    representatives.append(idx)
                    if representatives.count >= 3 {
                        poisoned = true
                        break
                    }
                }
            }
            if poisoned {
                for idx in indices {
                    descriptors[idx].stationStem = nil
                    descriptors[idx].stationMergeKey = nil
                }
            }
        }
    }

    private static func namesCompatible(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> Bool {
        if lhs.normalizedBaseName == rhs.normalizedBaseName { return true }
        if !lhs.compactName.isEmpty, lhs.compactName == rhs.compactName { return true }
        if let sign = lhs.callSignMergeKey, sign == rhs.callSignMergeKey { return true }
        if lhs.semanticTokens == rhs.semanticTokens { return true }
        guard lhs.numericTokens == rhs.numericTokens else { return false }

        let lhsHasPlus = lhs.semanticTokens.contains { $0.hasSuffix("+") }
        let rhsHasPlus = rhs.semanticTokens.contains { $0.hasSuffix("+") }
        guard lhsHasPlus == rhsHasPlus else { return false }

        let lhsJoined = lhs.semanticTokens.joined()
        let rhsJoined = rhs.semanticTokens.joined()
        if !lhsJoined.isEmpty && lhsJoined == rhsJoined { return true }

        if lhs.slashVariants.contains(where: { $0 == rhs.semanticTokens || $0.joined() == rhsJoined }) {
            return true
        }
        if rhs.slashVariants.contains(where: { $0 == lhs.semanticTokens || $0.joined() == lhsJoined }) {
            return true
        }

        var rhsCounts: [String: Int] = [:]
        for token in rhs.semanticTokens { rhsCounts[token, default: 0] += 1 }
        var unmatchedLeft: [String] = []
        for token in lhs.semanticTokens {
            if let count = rhsCounts[token], count > 0 {
                rhsCounts[token] = count - 1
            } else {
                unmatchedLeft.append(token)
            }
        }
        var lhsCounts: [String: Int] = [:]
        for token in lhs.semanticTokens { lhsCounts[token, default: 0] += 1 }
        var unmatchedRight: [String] = []
        for token in rhs.semanticTokens {
            if let count = lhsCounts[token], count > 0 {
                lhsCounts[token] = count - 1
            } else {
                unmatchedRight.append(token)
            }
        }

        if unmatchedLeft.isEmpty && unmatchedRight.isEmpty { return true }
        guard !unmatchedLeft.isEmpty && !unmatchedRight.isEmpty else { return false }

        if unmatchedLeft.joined() == unmatchedRight.joined() { return true }

        if unmatchedLeft.count == 1 && unmatchedRight.count >= 2,
           unmatchedLeft[0].count >= 2,
           unmatchedLeft[0] == String(unmatchedRight.compactMap(\.first)) {
            return true
        }
        if unmatchedRight.count == 1 && unmatchedLeft.count >= 2,
           unmatchedRight[0].count >= 2,
           unmatchedRight[0] == String(unmatchedLeft.compactMap(\.first)) {
            return true
        }

        if unmatchedLeft.count == unmatchedRight.count {
            return zip(unmatchedLeft, unmatchedRight).allSatisfy(tokensRoughlyMatch)
        }
        return false
    }

    private static let abbreviations: [String: String] = [
        "nat": "national", "geo": "geographic", "intl": "international", "int": "international", "doc": "documentary",
        "docu": "documentary", "ent": "entertainment", "disc": "discovery", "inv": "investigation", "chan": "channel",
        "comm": "community", "univ": "university", "prem": "premier", "champ": "championship", "scot": "scotland"
    ]

    private static func tokensRoughlyMatch(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        guard !lhs.hasSuffix("+") && !rhs.hasSuffix("+") else { return false }
        let minLen = min(lhs.count, rhs.count)
        let maxLen = max(lhs.count, rhs.count)
        if abbreviations[lhs] == rhs || abbreviations[rhs] == lhs { return true }
        if lhs == rhs + "tv" || rhs == lhs + "tv" { return true }
        if maxLen >= 6, minLen >= 5, lhs.first == rhs.first, lhs.filter(\.isNumber) == rhs.filter(\.isNumber) {
            return levenshteinDistance(lhs, rhs, limit: 1) <= 1
        }
        return false
    }

    private static func levenshteinDistance(_ lhs: String, _ rhs: String, limit: Int) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if abs(a.count - b.count) > limit { return limit + 1 }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > limit { return limit + 1 }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }

    private static func channelPrecedes(
        _ lhs: ChannelDescriptor,
        _ rhs: ChannelDescriptor,
        priorityRank: [String: Int],
        programsByChannelID: [String: [LiveTVProgram]],
        measuredQuality: LiveChannelMeasuredQualityStore?,
        unhealthyChannelIDs: Set<String>,
        now: Date
    ) -> Bool {
        let lHealthy = !unhealthyChannelIDs.contains(lhs.channel.id)
        let rHealthy = !unhealthyChannelIDs.contains(rhs.channel.id)
        if lHealthy != rHealthy { return lHealthy }

        let lScore = qualityScore(for: lhs, measuredQuality: measuredQuality)
        let rScore = qualityScore(for: rhs, measuredQuality: measuredQuality)
        if lScore != rScore { return lScore > rScore }

        let lPriority = priorityRank[lhs.sourceKey] ?? Int.max
        let rPriority = priorityRank[rhs.sourceKey] ?? Int.max
        if lPriority != rPriority { return lPriority < rPriority }

        let lHasCurrentEPG = hasCurrentOrUpcomingPrograms(programsByChannelID[lhs.channel.id], now: now)
        let rHasCurrentEPG = hasCurrentOrUpcomingPrograms(programsByChannelID[rhs.channel.id], now: now)
        if lHasCurrentEPG != rHasCurrentEPG { return lHasCurrentEPG }

        return (lhs.sourceKey, lhs.channel.id) < (rhs.sourceKey, rhs.channel.id)
    }

    private static func qualityScore(
        for descriptor: ChannelDescriptor,
        measuredQuality: LiveChannelMeasuredQualityStore?
    ) -> (tier: Int, certified: Int, nonBackup: Int, extras: Int) {
        let channel = descriptor.channel
        let tags = descriptor.parsedTags
        let key = channel.qualityKey
        let measured = measuredQuality?.label(sourceID: key.sourceID, channelID: key.channelID)
        let certified4K = measuredQuality?.isCertified4K(sourceID: key.sourceID, channelID: key.channelID) ?? false

        let tier: Int
        if certified4K || measured == .ultraHD {
            tier = 85
        } else if let measured {
            switch measured {
            case .ultraHD: tier = 85
            case .fullHD: tier = 65
            case .hd: tier = 45
            case .sd: tier = 15
            }
        } else if tags.contains(.k8) {
            tier = 90
        } else if tags.contains(.k4) || tags.contains(.uhd) {
            tier = 75
        } else if tags.contains(.fhd) {
            tier = 55
        } else if tags.contains(.hd) {
            tier = 35
        } else if channel.name.range(of: #"(?i)(?:^|[\s(\[])sd(?:$|[\s)\]])"#, options: .regularExpression) != nil {
            tier = 15
        } else {
            tier = 25
        }

        var extras = 0
        if tags.contains(.hdr) { extras += 4 }
        if tags.contains(where: { if case .fps(let rate) = $0 { return rate >= 50 }; return false }) { extras += 2 }
        if tags.contains(.raw) { extras += 1 }

        return (tier, certified4K ? 1 : 0, descriptor.isBackup ? 0 : 1, extras)
    }

    private static func pickGuideDonor(
        from ranked: [ChannelDescriptor],
        programsByChannelID: [String: [LiveTVProgram]],
        priorityRank: [String: Int],
        now: Date
    ) -> (donorID: String?, programs: [LiveTVProgram]) {
        let candidates = ranked.compactMap { descriptor -> (descriptor: ChannelDescriptor, programs: [LiveTVProgram])? in
            let programs = programsByChannelID[descriptor.channel.id] ?? []
            guard !programs.isEmpty else { return nil }
            return (descriptor, programs)
        }
        guard !candidates.isEmpty else { return (nil, []) }
        let winner = candidates.min { lhs, rhs in
            let lCurrent = hasCurrentOrUpcomingPrograms(lhs.programs, now: now)
            let rCurrent = hasCurrentOrUpcomingPrograms(rhs.programs, now: now)
            if lCurrent != rCurrent { return lCurrent }
            let lPriority = priorityRank[lhs.descriptor.sourceKey] ?? Int.max
            let rPriority = priorityRank[rhs.descriptor.sourceKey] ?? Int.max
            if lPriority != rPriority { return lPriority < rPriority }
            if lhs.programs.count != rhs.programs.count { return lhs.programs.count > rhs.programs.count }
            return lhs.descriptor.channel.id < rhs.descriptor.channel.id
        }
        guard let winner else { return (nil, []) }
        let sortedPrograms = winner.programs.sorted {
            $0.start == $1.start ? $0.id < $1.id : $0.start < $1.start
        }
        return (winner.descriptor.channel.id, sortedPrograms)
    }

    private static func hasCurrentOrUpcomingPrograms(_ programs: [LiveTVProgram]?, now: Date) -> Bool {
        guard let programs else { return false }
        return programs.contains { $0.end > now }
    }

    private static func canonicalLogicalID(
        for items: [ChannelDescriptor],
        primary: LiveTVChannel
    ) -> String {
        let country = items.compactMap(\.country).first
        let defaultLang = country.flatMap(defaultLanguage(forCountry:))
        let explicitNonDefaultLang = items.compactMap(\.language).first { $0 != defaultLang }
        let langSuffix = explicitNonDefaultLang.map { "|lang:\($0)" } ?? ""
        if items.allSatisfy({ $0.kind == .showLoop }), let loopKey = items.compactMap(\.loopMergeKey).sorted().first {
            return "logical:\(loopKey)"
        }
        if let stationKey = items.compactMap(\.stationMergeKey).sorted().first {
            return "logical:\(stationKey)\(langSuffix)"
        }
        if let canonicalKey = items.compactMap(\.canonicalMergeKey).sorted().first {
            return "logical:\(canonicalKey)\(langSuffix)"
        }
        if let loopKey = items.compactMap(\.loopMergeKey).sorted().first {
            return "logical:\(loopKey)\(langSuffix)"
        }
        return primary.id
    }

    private static func computeNearMisses(
        descriptors: [ChannelDescriptor],
        groups: [[Int]]
    ) -> [LiveTVChannelDeduplicationNearMiss] {
        var groupByIndex = [Int](repeating: 0, count: descriptors.count)
        for (number, members) in groups.enumerated() { for index in members { groupByIndex[index] = number } }
        var byBase: [String: [Int]] = [:]
        for index in descriptors.indices {
            let item = descriptors[index]
            guard item.isMergeable, !item.compactName.isEmpty else { continue }
            byBase[item.compactName, default: []].append(index)
        }
        var misses: [LiveTVChannelDeduplicationNearMiss] = []
        var seenPairs = Set<String>()
        for (base, indices) in byBase.sorted(by: { $0.key < $1.key }) where indices.count > 1 {
            for i in 0..<indices.count {
                for j in (i + 1)..<indices.count {
                    let a = indices[i], b = indices[j]
                    guard groupByIndex[a] != groupByIndex[b] else { continue }
                    let lhs = descriptors[a], rhs = descriptors[b]
                    guard lhs.sourceKey != rhs.sourceKey else { continue }
                    let reason = separationReason(lhs, rhs)
                    let pairKey = "\(base)|\(min(lhs.sourceKey, rhs.sourceKey))|\(max(lhs.sourceKey, rhs.sourceKey))|\(reason.prefix { $0 != "(" })"
                    guard seenPairs.insert(pairKey).inserted else { continue }
                    misses.append(LiveTVChannelDeduplicationNearMiss(
                        baseName: base,
                        leftSource: lhs.sourceKey,
                        leftName: LiveTVGuideSnapshot.clean(lhs.channel.name),
                        rightSource: rhs.sourceKey,
                        rightName: LiveTVGuideSnapshot.clean(rhs.channel.name),
                        reason: reason
                    ))
                    if misses.count >= 5_000 { return misses }
                }
            }
        }
        return misses
    }

    private static func separationReason(_ lhs: ChannelDescriptor, _ rhs: ChannelDescriptor) -> String {
        if lhs.country != rhs.country {
            return "country(\(lhs.country ?? "nil") vs \(rhs.country ?? "nil"))"
        }
        if lhs.namesOther != rhs.namesOther {
            return "guideID(\(lhs.namesOther ?? "own") vs \(rhs.namesOther ?? "own"))"
        }
        if lhs.filing != rhs.filing {
            return "filing(\(lhs.filing.map { "\($0)" } ?? "nil") vs \(rhs.filing.map { "\($0)" } ?? "nil"))"
        }
        if lhs.unexplainedNotes != rhs.unexplainedNotes {
            return "note(\(lhs.unexplainedNotes.sorted()) vs \(rhs.unexplainedNotes.sorted()))"
        }
        let left = lhs.language ?? lhs.country.flatMap(defaultLanguage(forCountry:))
        if left != rhs.language ?? rhs.country.flatMap(defaultLanguage(forCountry:)) {
            return "language(\(lhs.language ?? "nil") vs \(rhs.language ?? "nil"))"
        }
        if lhs.plusShift != rhs.plusShift {
            return "shift(\(lhs.plusShift ?? "none") vs \(rhs.plusShift ?? "none"))"
        }
        if lhs.feedQualifiers != rhs.feedQualifiers {
            return "feedQualifier(\(lhs.feedQualifiers.sorted()) vs \(rhs.feedQualifiers.sorted()))"
        }
        if lhs.callSign != rhs.callSign {
            return "callSign(\(lhs.callSign ?? "nil") vs \(rhs.callSign ?? "nil"))"
        }
        if lhs.places != rhs.places {
            return "region(\(lhs.places.joined(separator: "-")) vs \(rhs.places.joined(separator: "-")))"
        }
        if lhs.stationStem != rhs.stationStem {
            return "stationID(\(lhs.stationStem ?? "nil") vs \(rhs.stationStem ?? "nil"))"
        }
        if lhs.kind != rhs.kind { return "kind(\(lhs.kind) vs \(rhs.kind))" }
        return "unplacedOrGeneric(\(lhs.canonicalMergeKey ?? "nil") vs \(rhs.canonicalMergeKey ?? "nil"))"
    }

    private static func defaultLanguage(forCountry code: String) -> String? {
        switch code {
        case "CA", "US", "GB", "AU", "NZ", "IE": "EN"
        case "FR": "FR"
        case "DE", "AT": "DE"
        case "ES", "MX": "ES"
        case "IT": "IT"
        case "PT", "BR": "PT"
        case "NL": "NL"
        case "JP": "JA"
        default: nil
        }
    }

    private static let genericOnlyNames: Set<String> = [
        "news", "sports", "movies", "music", "kids", "live", "tv", "channel", "hd", "4k", "uhd", "radio", "ppv", "event"
    ]

    private static let qualityWords: Set<String> = [
        "uhd", "fhd", "hd", "sd", "4k", "8k", "hdr10", "hdr", "hevc", "h264", "h265", "raw", "backup", "bk", "vip", "lq"
    ]
    private static let posix = Locale(identifier: "en_US_POSIX")

    private static func folded(_ text: String) -> String {
        text.utf8.allSatisfy { $0 < 0x80 }
            ? text.lowercased()
            : text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
    }

    static func normalizeBaseName(_ cleaned: String, country: String?) -> String {
        var tokens: [String] = []
        var current = ""
        var bracketStart: Int?
        func flush() {
            if !current.isEmpty { tokens.append(current); current = "" }
        }
        for character in folded(cleaned) {
            switch character {
            case "&": flush(); tokens.append("and")
            case "'", "’", "`", "*": continue
            case "(", "[": flush(); bracketStart = tokens.count
            case ")", "]":
                flush()
                if let start = bracketStart, start > 0, start < tokens.count {
                    let inner = tokens[start...].joined()
                    let isMark = inner.count == 1 && inner.allSatisfy(\.isLetter)
                    if isMark || isBracketedCallSign(inner) { tokens.removeSubrange(start...) }
                }
                bracketStart = nil
            default:
                if character.isLetter || character.isNumber || character == "+" { current.append(character) } else { flush() }
            }
        }
        flush()

        var kept: [String] = []
        for (index, token) in tokens.enumerated() {
            if qualityWords.contains(token) || isPictureSize(token) { continue }
            let next = index + 1 < tokens.count ? tokens[index + 1] : ""
            if token == "fps" || (next == "fps" && token.allSatisfy(\.isNumber)) { continue }
            if token.hasSuffix("fps"), token.dropLast(3).allSatisfy(\.isNumber) { continue }
            if token == "h", next == "264" || next == "265" { continue }
            if token == "264" || token == "265", index > 0, tokens[index - 1] == "h" { continue }
            kept.append(token)
        }
        if let country, kept.count > 1, let last = kept.last {
            let countryWords: [String: Set<String>] = ["CA": ["canada", "ca"], "US": ["usa", "us"], "GB": ["uk", "gb"]]
            if countryWords[country]?.contains(last) == true { kept.removeLast() }
            let provinces: Set<String> = ["bc", "ab", "sk", "mb", "on", "qc", "nb", "ns", "nl", "pe"]
            if country == "CA", kept.count > 2, provinces.contains(last), LiveTVGazetteer.canadaCities.contains(kept[kept.count - 2]) {
                kept.removeLast()
            }
        }
        return kept.joined(separator: " ")
    }

    private static func isPictureSize(_ token: String) -> Bool {
        (4...5).contains(token.count) && (token.last == "p" || token.last == "i") && token.dropLast().allSatisfy(\.isNumber)
    }

    private static func isBracketedCallSign(_ text: String) -> Bool {
        guard let first = text.first, "kwc".contains(first), text.count >= 4 else { return false }
        guard text.prefix(4).allSatisfy(\.isLetter) else { return false }
        let suffix = text.dropFirst(4)
        return suffix.isEmpty || ["tv", "dt", "cd", "ld", "lp"].contains { suffix.hasPrefix($0) && suffix.dropFirst(2).allSatisfy(\.isNumber) }
    }

    private static func compactIdentity(of normalized: String) -> String {
        joined(extractSemanticTokens(from: normalized, keepingFiller: true).tokens)
    }

    private static func joined(_ words: [String]) -> String {
        var text = ""
        for word in words {
            if text.last?.isNumber == true, word.first?.isNumber == true { text += "." }
            text += word
        }
        return text
    }

    private static func loopTitleParts(_ title: String) -> (key: String, year: String?) {
        var words = normalizeBaseName(title, country: nil).split(separator: " ").map(String.init)
        var year: String?
        if let last = words.last, words.count > 1, last.count == 4, last.allSatisfy(\.isNumber), title.contains("(\(last))") {
            year = last
            words.removeLast()
        }
        return (joined(words), year)
    }

    private static let usStates: Set<String> = [
        "al", "ak", "az", "ar", "ca", "co", "ct", "de", "dc", "fl", "ga", "hi", "id", "il", "in", "ia", "ks", "ky", "la", "me", "md",
        "ma", "mi", "mn", "ms", "mo", "mt", "ne", "nv", "nh", "nj", "nm", "ny", "nc", "nd", "oh", "ok", "or", "pa", "ri", "sc", "sd",
        "tn", "tx", "ut", "vt", "va", "wa", "wv", "wi", "wy"
    ]

    private static func market(normalized: String, callSign: String?) -> (network: String, number: String?, city: String)? {
        var words = normalized.split(separator: " ").map(String.init)
        if let first = words.first, let digit = first.firstIndex(where: \.isNumber), digit != first.startIndex,
           first[digit...].allSatisfy(\.isNumber) {
            words.replaceSubrange(0...0, with: [String(first[..<digit]), String(first[digit...])])
        }
        guard words.count >= 2, let network = LiveTVCallSignData.networks[words.removeFirst()] else { return nil }
        var number: String?
        if let first = words.first, first.count <= 2, first.allSatisfy(\.isNumber) {
            number = String(Int(first) ?? 0)
            words.removeFirst()
        }
        if words.count > 1, words[0] == "net" { words.removeFirst() }
        if let callSign { words.removeAll { $0 == callSign.lowercased() } }
        if words.count > 2, words.suffix(2) == ["d", "c"] { words.removeLast(2) }
        if words.count > 1, let last = words.last, usStates.contains(last) || last == "dc" { words.removeLast() }
        let city = words.joined(separator: " ")
        let isKnown = number != nil ? !city.isEmpty && !city.contains(where: \.isNumber) : LiveTVGazetteer.usMarkets.contains(city)
        return isKnown ? (network, number, city) : nil
    }

    private static let scheduledSlotRegex = try? NSRegularExpression(
        pattern: #"\d\s*[:|\-]\s*$|^\s*:\s*[A-Z]+\s+\d+\s*$|\bvs?\b.*\d{1,2}(?:[:.]\d{2}|\s?[ap]m)|\d\s*[:|\-].*\bvs?\b"#,
        options: .caseInsensitive)

    private static func isScheduledSlot(_ name: String) -> Bool {
        guard name.utf8.contains(where: { (0x30...0x39).contains($0) }) else { return false }
        return scheduledSlotRegex?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private static let placeholderStationStems: Set<String> = [
        "ts", "0", "none", "null", "na", "unknown", "dummy", "default",
        "placeholder", "test", "noepg", "epg", "tv", "hd", "sd", "fhd", "uhd", "4k"
    ]

    private static let semanticFillerTokens: Set<String> = [
        "tv", "channel", "network", "the", "hq", "uk", "us", "usa", "ca", "canada", "gb"
    ]

    private static let numberWordMap: [String: String] = [
        "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
        "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10"
    ]

    private static let singularTokenMap: [String: String] = [
        "sports": "sport", "events": "event", "movies": "movie", "hits": "hit",
        "premiere": "premier", "premieres": "premier", "classics": "classic",
        "originals": "original", "documentaries": "documentary", "kids": "kid",
        "darts": "dart"
    ]

    private static func semanticTokenInfo(
        cleaned: String,
        normalizedBaseName: String,
        country: String?
    ) -> (tokens: [String], numbers: [String], slashVariants: [[String]]) {
        let base = extractSemanticTokens(from: normalizedBaseName)
        var variants: [[String]] = []
        if cleaned.contains("/") {
            let parts = cleaned.split(separator: "/").map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count >= 2 {
                let firstNorm = normalizeBaseName(parts[0], country: country)
                let firstTokens = extractSemanticTokens(from: firstNorm).tokens
                if !firstTokens.isEmpty {
                    variants.append(firstTokens)
                }
                let prefixWords = parts[0].split(whereSeparator: \.isWhitespace).dropLast()
                if !prefixWords.isEmpty {
                    let prefix = prefixWords.joined(separator: " ")
                    for tail in parts.dropFirst() where !tail.isEmpty {
                        let combinedNorm = normalizeBaseName("\(prefix) \(tail)", country: country)
                        let combinedTokens = extractSemanticTokens(from: combinedNorm).tokens
                        if !combinedTokens.isEmpty && !variants.contains(combinedTokens) {
                            variants.append(combinedTokens)
                        }
                    }
                }
            }
        }
        return (base.tokens, base.numbers, variants)
    }

    private static func extractSemanticTokens(
        from normalized: String, keepingFiller: Bool = false
    ) -> (tokens: [String], numbers: [String]) {
        var expanded: [String] = []
        for rawToken in normalized.split(separator: " ") {
            let token = String(rawToken)
            if token == "+" {
                expanded.append(token)
                continue
            }
            let hasTrailingPlus = token.hasSuffix("+")
            let body = hasTrailingPlus ? String(token.dropLast()) : token
            let pieces = splitLetterDigitBoundaries(body)
            for (idx, piece) in pieces.enumerated() {
                var mapped = numberWordMap[piece] ?? singularTokenMap[piece] ?? piece
                if hasTrailingPlus && idx == pieces.count - 1 {
                    mapped += "+"
                }
                expanded.append(mapped)
            }
        }
        let filtered = keepingFiller ? expanded : expanded.filter { !semanticFillerTokens.contains($0) }
        let finalTokens = filtered.isEmpty ? expanded : filtered
        let numbers = finalTokens.filter { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        return (finalTokens, numbers)
    }

    private static func splitLetterDigitBoundaries(_ token: String) -> [String] {
        guard !token.isEmpty else { return [] }
        var pieces: [String] = []
        var current = ""
        var prevIsDigit: Bool?
        for ch in token {
            let isDigit = ch.isNumber
            if let prev = prevIsDigit, prev != isDigit, !current.isEmpty {
                pieces.append(current)
                current = ""
            }
            current.append(ch)
            prevIsDigit = isDigit
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func canonicalStationStem(of guideID: String) -> String? {
        let trimmed = guideID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !LiveTVGuideStationIndex.isPlaceholderID(trimmed),
              !trimmed.contains("://"),
              !trimmed.contains("|"),
              !trimmed.contains(where: \.isWhitespace) else {
            return nil
        }
        let structuredPattern = #"\.(?:[A-Za-z]{2}\d*|com|org|net)(?:@[^\s|]+)?$"#
        guard trimmed.range(of: structuredPattern, options: .regularExpression) != nil else {
            return nil
        }
        let beforeAt = trimmed.split(separator: "@", maxSplits: 1).first.map(String.init) ?? trimmed
        let withoutRegion = beforeAt.replacingOccurrences(
            of: #"\.(?:[A-Za-z]{2}\d*|com|org|net)$"#,
            with: "",
            options: .regularExpression
        ).replacingOccurrences(
            of: #"[._-](?:HD|FHD|UHD|SD|4K)$"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        let folded = withoutRegion.lowercased().filter { $0.isLetter || $0.isNumber }
        guard folded.count >= 2, !placeholderStationStems.contains(folded) else { return nil }
        return folded
    }

    private static let stationCountryRegex = try? NSRegularExpression(pattern: #"\.([A-Za-z]{2})(?:\d+)?(?:@|$)"#)
    private static let callSignRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9])([KW][A-Z]{3}|C[BFIHJK][A-Z]{2})(?:-(?:TV|DT\d?))?(?![A-Z0-9])"#)

    private static func stationCountryCode(in guideID: String) -> String? {
        guard let match = stationCountryRegex?.firstMatch(in: guideID, range: NSRange(guideID.startIndex..., in: guideID)),
              let range = Range(match.range(at: 1), in: guideID) else { return nil }
        let code = guideID[range].uppercased()
        return code == "UK" ? "GB" : code
    }

    private static func wordsBeside(_ callSign: String, network: String, in normalized: String) -> String {
        let sign = callSign.lowercased()
        var words = normalized.split(separator: " ").map(String.init).filter { word in
            word.count > 1 && word != network && !word.hasPrefix(sign.prefix(4)) && !word.contains(where: \.isNumber) && !["tv", "dt", "cd", "ld", "lp"].contains(word)
        }
        if words.starts(with: ["united", "states"]) { words.removeFirst(2) }
        func isTown(_ words: [String]) -> Bool {
            let town = words.joined(separator: " ")
            return LiveTVGazetteer.usMarkets.contains(town) || LiveTVGazetteer.canadaCities.contains(town)
        }
        if isTown(words) || words.last.map({ usStates.contains($0) || $0 == "dc" }) == true && isTown(words.dropLast()) { return "" }
        return words.joined(separator: " ")
    }

    private static func explicitCallSign(in name: String) -> String? {
        let upper = name.uppercased()
        guard let regex = callSignRegex else { return nil }
        let nonCallSigns: Set<String> = [
            "KIDS", "KING", "WEST", "WINE", "WILD", "WIRE", "WORK", "LIFE",
            "CLUB", "CHEF", "CINE", "CITY", "CAFE", "COOL", "CASH", "CAST"
        ]
        for match in regex.matches(in: upper, range: NSRange(upper.startIndex..., in: upper)) {
            guard let range = Range(match.range(at: 1), in: upper) else { continue }
            let token = String(upper[range])
            if !nonCallSigns.contains(token), !LiveTVGazetteer.usMarkets.contains(token.lowercased()) { return token }
        }
        return nil
    }

    private static let feedByWord: [String: String] = [
        "east": "east", "eastern": "east", "west": "west", "pacific": "west", "mountain": "mountain", "central": "central",
        "atlantic": "atlantic", "alaska": "alaska", "hawaii": "hawaii", "international": "international"
    ]

    private static func feedQualifiers(in name: String, stationID: String?, isAffiliate: Bool) -> Set<String> {
        func scan(_ text: String) -> Set<String> {
            let words = text.lowercased().split { !$0.isLetter }.map(String.init)
            return Set(words.indices.compactMap { index in
                index > 0 && ["mid", "north", "south"].contains(words[index - 1]) ? nil : feedByWord[words[index]]
            })
        }
        let named = scan(name)
        guard let stationID, !isAffiliate else { return named }
        var stated = scan(stationID)
        for feed in ["west", "east"]
        where stationID.range(of: #"(?<!mid|north|south)\#(feed)\.(?:us|ca)\d*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
            stated.insert(feed)
        }
        return named.union(stated)
    }

    private static func exportFeeds(in name: String, country: String?) -> Set<String> {
        let words = Set(name.uppercased().split { !$0.isLetter }.map(String.init))
        return Set(["USA": "US", "UK": "GB", "CANADA": "CA"].filter { words.contains($0.key) && $0.value != country }.map { "for " + $0.value })
    }

    private static func groupShifts(in groups: [String]) -> Set<String> {
        Set(groups.compactMap { group in
            guard group.contains("+") || group.contains("-"),
                  let range = group.range(of: #"[+-]\s?\d{1,2}\s?[Hh](?![A-Za-z])"#, options: .regularExpression) else { return nil }
            return "shift " + group[range].filter { !$0.isWhitespace }.uppercased()
        })
    }

    private static let bracketedCode = try? NSRegularExpression(pattern: #"(?<=\s)[(\[]\s*(\p{L}{1,12})\s*[)\]]"#)

    private static func unexplainedNotes(in name: String, country: String?, language: String?) -> Set<String> {
        guard name.contains(where: { $0 == "(" || $0 == "[" }), let bracketedCode else { return [] }
        let isNorthAmerican = country == "US" || country == "CA"
        let own = Set([country, language, country == "GB" ? "UK" : nil].compactMap { $0 })
        var notes = Set<String>()
        for match in bracketedCode.matches(in: name, range: NSRange(name.startIndex..., in: name)) {
            guard let range = Range(match.range(at: 1), in: name) else { continue }
            let text = name[range].uppercased()
            if text.count == 1 {
                if text != "R", !isNorthAmerican { notes.insert(text) }
                continue
            }
            guard text != "NA", !own.contains(text), !qualityWords.contains(text.lowercased()),
                  !(isNorthAmerican && text.count == 2 && !["EN", "FR", "ES"].contains(text)),
                  let place = LiveTVChannelLabelParser.place(in: text) else { continue }
            let code = place.language ?? place.country ?? text
            if !own.contains(code) { notes.insert(code) }
        }
        return notes
    }

    private static let shiftRegex = try? NSRegularExpression(
        pattern: #"(?:\+|(?<=\s)\+\s*|plus\s?)([1-3])(?![0-9])(?:\s?h(?:r|our)?s?\b)?"#, options: .caseInsensitive)

    private static func plusShift(in name: String, stationID: String?) -> String? {
        let combined = "\(name) \(stationID ?? "")".lowercased()
        guard combined.contains("+") || combined.contains("plus"),
              let match = shiftRegex?.firstMatch(in: combined, range: NSRange(combined.startIndex..., in: combined)),
              let range = Range(match.range(at: 1), in: combined) else { return nil }
        return "+\(combined[range])"
    }

    private static func removingShift(_ name: String) -> String {
        shiftRegex?.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: " ") ?? name
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
