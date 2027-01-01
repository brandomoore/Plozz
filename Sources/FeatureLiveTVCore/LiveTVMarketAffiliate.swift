import Foundation

struct LiveTVMarketAffiliate {
    let market: String
    let network: String
    let dial: String
    let sign: String

    init?(_ title: String) {
        guard title.hasPrefix("CA:") || title.hasPrefix("CA|"), !title.contains("+"), !title.contains("#") else { return nil }
        let fields = title.components(separatedBy: CharacterSet(charactersIn: ":|"))
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard fields.count == 3, fields[1].components(separatedBy: "-").allSatisfy({
            LiveTVGazetteer.usMarkets.contains($0) && !LiveTVGazetteer.canadaCities.contains($0)
        }) else { return nil }
        let words = LiveTVGuideStationIndex.words(of: fields[2].replacingOccurrences(of: " ᴿᴬᵂ", with: ""))
        guard words.count == 3 || (words.count == 4 && ["dt", "cd", "ld", "lp", "tv"].contains(words[3])),
              let network = LiveTVCallSignData.networks[words[0]],
              let number = Int(words[1]), (1...99).contains(number), String(number) == words[1],
              words[2].count == 4, words[2].hasPrefix("k"), words[2].allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        self.network = network
        market = fields[1]
        dial = words[1]
        sign = words[2]
    }

    struct Index {
        private var icons = [String: Set<URL>]()
        private var labels = [String: [String]]()

        mutating func add(stem: String, names: [String], icon: URL) {
            let key = stem.lowercased()
            let sign = String(key.prefix(4))
            guard sign.hasPrefix("k"), key.last == "1" else { return }
            let digits = String(key.reversed().prefix(while: \.isNumber).reversed())
            guard (2...3).contains(digits.count), [sign, sign + "dt", sign + "tv"].contains(String(key.dropLast(digits.count))) else { return }
            let station = sign + digits.dropLast()
            icons[station, default: []].insert(icon)
            labels[station, default: []] += names
        }

        func icon(for affiliate: LiveTVMarketAffiliate) -> URL? {
            let station = affiliate.sign + affiliate.dial
            guard let candidates = icons[station], candidates.count == 1,
                  let names = labels[station], !names.isEmpty else { return nil }
            for name in names {
                let words = LiveTVGuideStationIndex.words(of: name).filter { $0 != "hdtv" && $0 != "hd" }
                guard !name.contains("+"), let brand = words.first(where: { LiveTVCallSignData.networks[$0] != nil }),
                      LiveTVCallSignData.networks[brand] == affiliate.network else { return nil }
                let market = LiveTVGuideStationIndex.words(of: affiliate.market)
                guard words == [affiliate.sign, brand, affiliate.dial] ||
                        words == [brand, affiliate.sign] + market + ["ca"] else { return nil }
            }
            return candidates.first
        }
    }
}
