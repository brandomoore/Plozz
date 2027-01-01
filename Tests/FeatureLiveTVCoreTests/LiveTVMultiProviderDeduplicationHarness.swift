import CoreModels
import Foundation
@testable import FeatureLiveTVCore

/// Test-side adapter over the production `LiveTVChannelDeduplicator`, adding offline file
/// loaders (M3U/M3U8, `LiveTVGuideSnapshot`, Xtream JSON, TSV) and secret-free Markdown/JSON
/// audit reporting for synthetic and opt-in real-provider replay tests.
enum LiveTVDedupSpec {
    typealias MatchReason = LiveTVDeduplicationMatchReason
    typealias LogicalChannel = LiveTVLogicalChannel
    typealias NearMiss = LiveTVChannelDeduplicationNearMiss
    typealias EvaluationResult = LiveTVChannelDeduplicationResult

    struct Settings: Equatable, Sendable {
        var deduplicateChannels: Bool
        var providerPriority: [String]

        init(
            deduplicateChannels: Bool = true,
            providerPriority: [String] = []
        ) {
            self.deduplicateChannels = deduplicateChannels
            self.providerPriority = providerPriority
        }

        var options: LiveTVDeduplicationOptions {
            LiveTVDeduplicationOptions(
                isEnabled: deduplicateChannels,
                providerPriority: providerPriority
            )
        }
    }

    static func deduplicate(
        channels: [LiveTVChannel],
        settings: Settings = Settings(),
        programsByChannelID: [String: [LiveTVProgram]] = [:],
        resolvedStationByChannelID: [String: String] = [:],
        measuredQuality: LiveChannelMeasuredQualityStore? = nil,
        unhealthyChannelIDs: Set<String> = [],
        now: Date = Date(),
        collectNearMisses: Bool = false
    ) -> EvaluationResult {
        LiveTVChannelDeduplicator.deduplicate(
            channels: channels,
            options: settings.options,
            programsByChannelID: programsByChannelID,
            resolvedStationByChannelID: resolvedStationByChannelID,
            measuredQuality: measuredQuality,
            unhealthyChannelIDs: unhealthyChannelIDs,
            now: now,
            collectNearMisses: collectNearMisses
        )
    }

    // MARK: - Local Multi-Provider Replay & Secret-Free Audit Report

    struct ProviderInput: Sendable {
        let label: String
        let rawCount: Int
        let placeholderCount: Int
        let channels: [LiveTVChannel]
        let programsByChannelID: [String: [LiveTVProgram]]
    }

    struct AuditReport: Codable, Equatable, Sendable {
        struct ProviderSummary: Codable, Equatable, Sendable {
            let label: String
            let rawCount: Int
            let placeholderCount: Int
            let keptCount: Int
        }

        struct ClusterSample: Codable, Equatable, Sendable {
            let logicalID: String
            let reason: String
            let winnerSource: String
            let winnerName: String
            let memberCount: Int
            let sources: [String]
            let memberNames: [String]
            let gainedEPGFromPeer: Bool
        }

        let providers: [ProviderSummary]
        let totalRawKept: Int
        let totalLogical: Int
        let collapsedRows: Int
        let crossProviderClusters: Int
        let withinProviderOnlyClusters: Int
        let hybridClusters: Int
        let uniqueByProvider: [String: Int]
        let epgUpliftedCount: Int
        let largestClusters: [ClusterSample]
        let crossProviderSamples: [ClusterSample]
        let nearMisses: [NearMiss]

        func markdown() -> String {
            var lines: [String] = [
                "# Multi-Provider Live TV Deduplication Audit",
                "",
                "## Providers",
                "| Provider | Raw | Placeholders | Lineup Kept |",
                "| --- | ---: | ---: | ---: |"
            ]
            for provider in providers {
                lines.append("| \(provider.label) | \(provider.rawCount) | \(provider.placeholderCount) | \(provider.keptCount) |")
            }
            let reduction = totalRawKept > 0
                ? String(format: "%.1f%%", Double(collapsedRows) * 100.0 / Double(totalRawKept))
                : "0.0%"
            lines += [
                "",
                "## Summary",
                "- Kept rows across providers: **\(totalRawKept)**",
                "- Deduplicated logical channels: **\(totalLogical)** (-\(collapsedRows), \(reduction))",
                "- Cross-provider clusters (2+ providers): **\(crossProviderClusters)** (hybrid with within-provider variants: **\(hybridClusters)**)",
                "- Within-provider-only variant clusters: **\(withinProviderOnlyClusters)**",
                "- Channels gaining EPG from a peer provider: **\(epgUpliftedCount)**",
                "- Unique channels per provider: " + uniqueByProvider.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ", "),
                ""
            ]
            if !crossProviderSamples.isEmpty {
                lines += [
                    "## Cross-Provider Match Samples (up to 50)",
                    "| Winner | Sources | Reason | Members | EPG Uplift |",
                    "| --- | --- | --- | --- | --- |"
                ]
                for sample in crossProviderSamples {
                    let members = sample.memberNames.joined(separator: " ; ")
                    lines.append("| \(sample.winnerSource): \(sample.winnerName) | \(sample.sources.joined(separator: ", ")) | \(sample.reason) | \(members) | \(sample.gainedEPGFromPeer ? "yes" : "no") |")
                }
                lines.append("")
            }
            if !largestClusters.isEmpty {
                lines += [
                    "## Largest Merged Clusters (inspect for over-merging)",
                    "| Count | Winner | Sources | Members |",
                    "| ---: | --- | --- | --- |"
                ]
                for sample in largestClusters {
                    let members = sample.memberNames.joined(separator: " ; ")
                    lines.append("| \(sample.memberCount) | \(sample.winnerSource): \(sample.winnerName) | \(sample.sources.joined(separator: ", ")) | \(members) |")
                }
                lines.append("")
            }
            if !nearMisses.isEmpty {
                lines += [
                    "## Near-Miss Unmerged Cross-Provider Pairs (up to 50)",
                    "| Base Name | Left | Right | Reason Kept Apart |",
                    "| --- | --- | --- | --- |"
                ]
                for miss in nearMisses.prefix(5000) {
                    lines.append("| \(miss.baseName) | \(miss.leftSource): \(miss.leftName) | \(miss.rightSource): \(miss.rightName) | \(miss.reason) |")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    static func buildAuditReport(
        inputs: [ProviderInput],
        settings: Settings = Settings(),
        now: Date = Date()
    ) -> (evaluation: EvaluationResult, report: AuditReport) {
        let allChannels = inputs.flatMap(\.channels)
        var allPrograms: [String: [LiveTVProgram]] = [:]
        for input in inputs {
            for (channelID, programs) in input.programsByChannelID {
                allPrograms[channelID] = programs
            }
        }
        let evaluation = deduplicate(
            channels: allChannels,
            settings: settings,
            programsByChannelID: allPrograms,
            now: now,
            collectNearMisses: true
        )

        var crossProviderClusters = 0
        var withinProviderOnlyClusters = 0
        var hybridClusters = 0
        var uniqueByProvider: [String: Int] = Dictionary(uniqueKeysWithValues: inputs.map { ($0.label, 0) })

        for logical in evaluation.logicalChannels {
            let distinctSources = Set(logical.backingChannels.map { $0.configuredSourceID ?? $0.source.rawValue })
            if distinctSources.count > 1 {
                crossProviderClusters += 1
                if logical.backingChannels.count > distinctSources.count { hybridClusters += 1 }
            } else if logical.backingChannels.count > 1 {
                withinProviderOnlyClusters += 1
            } else if let source = distinctSources.first {
                uniqueByProvider[source, default: 0] += 1
            }
        }

        func makeSample(_ logical: LogicalChannel) -> AuditReport.ClusterSample {
            let gainedEPG = logical.guideDonorChannelID != nil
                && logical.guideDonorChannelID != logical.primary.id
                && (allPrograms[logical.primary.id] ?? []).isEmpty
            return AuditReport.ClusterSample(
                logicalID: LiveTVGuideSnapshot.clean(logical.id),
                reason: logical.matchReason.rawValue,
                winnerSource: logical.primary.configuredSourceID ?? logical.primary.source.rawValue,
                winnerName: LiveTVGuideSnapshot.clean(logical.primary.name),
                memberCount: logical.backingChannels.count,
                sources: logical.sourceIDs,
                memberNames: logical.backingChannels.map {
                    let src = $0.configuredSourceID ?? $0.source.rawValue
                    return "\(src): \(LiveTVGuideSnapshot.clean($0.name))"
                },
                gainedEPGFromPeer: gainedEPG
            )
        }

        let merged = evaluation.logicalChannels.filter(\.isCollapsed)
        let largest = merged.sorted { ($0.backingChannels.count, $0.id) > ($1.backingChannels.count, $1.id) }
            .prefix(30).map(makeSample)
        let crossSamples = evaluation.logicalChannels.filter(\.isMultiProvider)
            .sorted { ($0.backingChannels.count, $0.primary.name) > ($1.backingChannels.count, $1.primary.name) }
            .prefix(50).map(makeSample)

        let report = AuditReport(
            providers: inputs.map {
                .init(
                    label: $0.label,
                    rawCount: $0.rawCount,
                    placeholderCount: $0.placeholderCount,
                    keptCount: $0.channels.count
                )
            },
            totalRawKept: allChannels.count,
            totalLogical: evaluation.logicalChannels.count,
            collapsedRows: allChannels.count - evaluation.logicalChannels.count,
            crossProviderClusters: crossProviderClusters,
            withinProviderOnlyClusters: withinProviderOnlyClusters,
            hybridClusters: hybridClusters,
            uniqueByProvider: uniqueByProvider,
            epgUpliftedCount: evaluation.epgUpliftedCount,
            largestClusters: Array(largest),
            crossProviderSamples: Array(crossSamples),
            nearMisses: Array(evaluation.nearMisses.prefix(5000))
        )
        return (evaluation, report)
    }

    static func loadProviderInput(
        label: String,
        url: URL,
        lineup: LiveTVLineup? = .canadaUSAndUK
    ) throws -> ProviderInput {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        guard exists else { throw CocoaError(.fileReadNoSuchFile) }

        var parsedChannels: [LiveTVChannel] = []
        var programsByChannelID: [String: [LiveTVProgram]] = [:]

        if isDirectory.boolValue {
            let channelsURL = url.appendingPathComponent(LiveTVGuideSnapshot.channelsFileName)
            let directXtreamURL = url.appendingPathComponent("get_live_streams.json")
            let nestedXtreamURL = url.appendingPathComponent("catalog/get_live_streams.json")
            if FileManager.default.fileExists(atPath: channelsURL.path) {
                parsedChannels = try loadSnapshotChannels(label: label, fileURL: channelsURL)
                let guideURL = url.appendingPathComponent(LiveTVGuideSnapshot.guideFileName)
                if FileManager.default.fileExists(atPath: guideURL.path) {
                    programsByChannelID = try loadSnapshotPrograms(label: label, fileURL: guideURL)
                }
            } else if FileManager.default.fileExists(atPath: directXtreamURL.path) {
                parsedChannels = try loadXtreamJSONChannels(label: label, fileURL: directXtreamURL)
            } else if FileManager.default.fileExists(atPath: nestedXtreamURL.path) {
                parsedChannels = try loadXtreamJSONChannels(label: label, fileURL: nestedXtreamURL)
            } else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        } else {
            let ext = url.pathExtension.lowercased()
            if ext == "jsonl" {
                parsedChannels = try loadSnapshotChannels(label: label, fileURL: url)
            } else if ext == "json" {
                parsedChannels = try loadXtreamJSONChannels(label: label, fileURL: url)
            } else if ext == "tsv" || ext == "txt" {
                parsedChannels = try loadTSVChannels(label: label, fileURL: url)
            } else {
                let data = try Data(contentsOf: url)
                let imported = try LiveTVPlaylistParser().parse(data)
                parsedChannels = imported.channels.enumerated().map { index, channel in
                    LiveTVChannel(
                        id: "\(label):\(index):\(channel.id)",
                        number: channel.number,
                        name: channel.name,
                        category: channel.category,
                        symbol: channel.symbol,
                        accent: channel.accent,
                        source: .iptv,
                        tagline: "",
                        logoURL: nil,
                        streamURL: nil,
                        guideID: channel.guideID,
                        guideName: channel.guideName,
                        configuredSourceID: label,
                        language: channel.language,
                        country: channel.country,
                        groups: channel.groups
                    )
                }
            }
        }

        parsedChannels = LiveTVCountryConvention.normalizing(parsedChannels)
        if let lineup {
            let filtered = LiveTVLineupFilter.apply(lineup, to: parsedChannels)
            let keptIDs = Set(filtered.kept.map(\.id))
            let keptPrograms = programsByChannelID.filter { keptIDs.contains($0.key) }
            return ProviderInput(
                label: label,
                rawCount: parsedChannels.count,
                placeholderCount: filtered.summary.placeholders,
                channels: filtered.kept,
                programsByChannelID: keptPrograms
            )
        } else {
            return ProviderInput(
                label: label,
                rawCount: parsedChannels.count,
                placeholderCount: 0,
                channels: parsedChannels,
                programsByChannelID: programsByChannelID
            )
        }
    }

    private static func loadSnapshotChannels(label: String, fileURL: URL) throws -> [LiveTVChannel] {
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let rows = try LiveTVGuideSnapshot.decodeLines(LiveTVGuideSnapshot.Channel.self, from: text)
        return rows.enumerated().map { index, row in
            LiveTVChannel(
                id: "\(label):\(row.stableID)",
                number: row.number.flatMap(Int.init) ?? (index + 1),
                name: row.name,
                category: row.groups.first ?? "Live TV",
                symbol: row.isRadio ? "radio" : "tv",
                accent: index % 6,
                source: .iptv,
                tagline: "",
                guideID: row.epgID,
                guideName: row.tvgName,
                configuredSourceID: label,
                country: row.country,
                groups: row.groups
            )
        }
    }

    private static func loadSnapshotPrograms(label: String, fileURL: URL) throws -> [String: [LiveTVProgram]] {
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        let records = try LiveTVGuideSnapshot.decodeLines(LiveTVGuideSnapshot.GuideRecord.self, from: text)
        var byChannel: [String: [LiveTVProgram]] = [:]
        for (index, record) in records.enumerated() where record.type == "programme" {
            guard let channel = record.channel, let title = record.title,
                  let start = record.start, let end = record.end, start < end else { continue }
            let scopedID = "\(label):\(channel)"
            byChannel[scopedID, default: []].append(LiveTVProgram(
                id: "\(label):prog:\(index)",
                channelID: scopedID,
                title: title,
                subtitle: record.subTitle ?? "",
                start: start,
                end: end
            ))
        }
        return byChannel
    }

    private static func loadXtreamJSONChannels(label: String, fileURL: URL) throws -> [LiveTVChannel] {
        let data = try Data(contentsOf: fileURL)
        let raw = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        let categoryNamesByID = loadSiblingXtreamCategories(near: fileURL)
        return raw.enumerated().compactMap { index, entry in
            guard let name = entry["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let streamID: String
            if let num = entry["stream_id"] as? Int { streamID = String(num) }
            else if let str = entry["stream_id"] as? String { streamID = str }
            else { streamID = String(index) }

            var groups: [String] = []
            if let explicit = entry["category_name"] as? String, !explicit.isEmpty {
                groups.append(explicit)
            }
            if let rawIDs = entry["category_ids"] as? [Any] {
                for rawID in rawIDs {
                    let key = xtreamIDString(rawID)
                    if let key, let catName = categoryNamesByID[key], !catName.isEmpty, !groups.contains(catName) {
                        groups.append(catName)
                    }
                }
            }
            if let key = xtreamIDString(entry["category_id"]),
               let catName = categoryNamesByID[key],
               !catName.isEmpty,
               !groups.contains(catName)
            {
                groups.insert(catName, at: 0)
            }
            if groups.isEmpty {
                groups = ["Live TV"]
            }

            let epgID = (entry["epg_channel_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let num: Int
            if let n = entry["num"] as? Int { num = n }
            else if let s = entry["num"] as? String, let n = Int(s) { num = n }
            else { num = index + 1 }
            let streamType = (entry["stream_type"] as? String)?.lowercased()
            let symbol = streamType == "radio_streams" ? "radio" : "tv"

            return LiveTVChannel(
                id: "\(label):\(streamID)",
                number: num,
                name: name,
                category: groups.first ?? "Live TV",
                symbol: symbol,
                accent: index % 6,
                source: .iptv,
                tagline: "",
                guideID: epgID,
                configuredSourceID: label,
                groups: groups
            )
        }
    }

    private static func loadSiblingXtreamCategories(near fileURL: URL) -> [String: String] {
        let categoriesURL = fileURL.deletingLastPathComponent().appendingPathComponent("get_live_categories.json")
        guard FileManager.default.fileExists(atPath: categoriesURL.path),
              let data = try? Data(contentsOf: categoriesURL),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else {
            return [:]
        }
        var map: [String: String] = [:]
        map.reserveCapacity(rows.count)
        for row in rows {
            guard let id = xtreamIDString(row["category_id"]),
                  let name = row["category_name"] as? String,
                  !name.isEmpty
            else { continue }
            map[id] = name
        }
        return map
    }

    private static func xtreamIDString(_ value: Any?) -> String? {
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let num = value as? Int {
            return String(num)
        }
        if let num = value as? NSNumber {
            return num.stringValue
        }
        return nil
    }

    private static func loadTSVChannels(label: String, fileURL: URL) throws -> [LiveTVChannel] {
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        return text.split(separator: "\n").enumerated().compactMap { index, line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, !parts[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let group = parts.count >= 3 && !parts[2].isEmpty ? parts[2] : "Live TV"
            let guideID = parts.count >= 4 && !parts[3].isEmpty ? parts[3] : nil
            return LiveTVChannel(
                id: "\(label):\(parts[0])",
                number: index + 1,
                name: parts[1],
                category: group,
                symbol: "tv",
                accent: index % 6,
                source: .iptv,
                tagline: "",
                guideID: guideID,
                configuredSourceID: label,
                groups: [group]
            )
        }
    }
}
