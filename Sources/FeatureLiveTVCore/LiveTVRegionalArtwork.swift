import Foundation

struct LiveTVRegionalArtwork {
    private struct Edition: Hashable {
        let brand: String
        let place: String
    }

    private var editions: [Edition: Set<URL>] = [:]
    private var markets: [String: [URL: Set<String>]] = [:]
    private var local: [String: [String: Set<URL>]] = [:]

    mutating func addCanadianLabel(_ name: String, icon: URL) {
        guard let edition = Self.edition(name, guide: true) else { return }
        editions[edition, default: []].insert(icon)
        markets[edition.brand, default: [:]][icon, default: []].insert(edition.place)
    }

    func canadianIcon(for name: String) -> URL? {
        guard let edition = Self.edition(name, guide: false) else { return nil }
        if let urls = editions[edition] { return urls.count == 1 ? urls.first : nil }
        guard let candidates = markets[edition.brand], candidates.count == 1,
              let only = candidates.first, only.value.count >= 2 else { return nil }
        return only.key
    }

    private static func edition(_ name: String, guide: Bool) -> Edition? {
        let title = LiveTVTMDbLogoMatcher.primaryKey(name)
        guard !title.contains("+"), !title.contains("#") else { return nil }
        var words = LiveTVGuideStationIndex.words(of: title)
        guard words.count >= 2, let brand = words.first, brand.count >= 3,
              brand.allSatisfy(\.isLetter), !LiveTVGuideStationData.genericCategoryWords.contains(brand) else { return nil }
        words.removeFirst()
        if guide, let sign = words.first, sign.count == 4, sign.hasPrefix("c"),
           title.lowercased().contains("(\(sign))") { words.removeFirst() }
        if guide, words.last == "hdtv" { words.removeLast() }
        if guide, words.count >= 2, let province = words.last, province.count == 2,
           province == "on" || LiveTVGazetteer.canadaRegions.contains(province) { words.removeLast() }
        let place = words.joined(separator: " ")
        guard LiveTVGazetteer.canadaCities.contains(place) || LiveTVGazetteer.canadaRegions.contains(place) else { return nil }
        return Edition(brand: brand, place: place)
    }

    mutating func addAffiliate(network: String, sign: String, icon: URL) {
        local[sign, default: [:]][network, default: []].insert(icon)
    }

    func affiliateIcon(network: String, sign: String) -> URL? {
        guard let entries = local[sign], entries.count == 1, let urls = entries[network], urls.count == 1 else { return nil }
        return urls.first
    }
}
