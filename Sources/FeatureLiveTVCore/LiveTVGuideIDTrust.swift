import CoreModels
import Foundation

struct LiveTVGuideIDTrust {
    private static let unrelatedNames = 3
    private var fillerIDs: Set<String> = []

    init(rows: some Sequence<LiveTVCountryConvention.Row>) {
        var namesByID: [String: Set<String>] = [:]
        for row in rows {
            guard let id = row.guideID, !id.isEmpty else { continue }
            let guideName = row.guideName.flatMap { $0.isEmpty ? nil : $0 }
            namesByID[id.lowercased(), default: []].insert(guideName ?? row.name)
        }
        for (id, names) in namesByID where names.count >= Self.unrelatedNames {
            let station = Self.pieces(Self.station(id))
            var strangers: [Set<String>] = []
            for name in names.sorted() {
                let pieces = Self.pieces(name)
                guard !pieces.isEmpty, pieces.isDisjoint(with: station), strangers.allSatisfy(pieces.isDisjoint) else { continue }
                strangers.append(pieces)
                if strangers.count == Self.unrelatedNames { fillerIDs.insert(id); break }
            }
        }
    }

    func isFiller(_ row: LiveTVCountryConvention.Row) -> Bool {
        guard let id = row.guideID?.lowercased(), fillerIDs.contains(id) else { return false }
        let name = Self.pieces(row.name)
        return !name.isEmpty && name.isDisjoint(with: Self.pieces(Self.station(id)))
    }

    private static func station(_ id: String) -> String {
        let id = id.split(separator: "@").first.map(String.init) ?? id
        guard let dot = id.lastIndex(of: "."), id.distance(from: dot, to: id.endIndex) <= 4 else { return id }
        return String(id[..<dot])
    }

    private static func pieces(_ text: String) -> Set<String> {
        let folded = Array(text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).utf8.filter {
            $0 >= 0x61 && $0 <= 0x7A || $0 >= 0x30 && $0 <= 0x39
        })
        guard folded.count >= 3 else { return [] }
        return Set((0...(folded.count - 3)).map { String(decoding: folded[$0..<($0 + 3)], as: UTF8.self) })
    }
}
