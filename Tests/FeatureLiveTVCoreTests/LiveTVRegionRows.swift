/// Channel names whose place is known because of how the row is built. Each format is a way playlists write a local station; the
/// expected place comes from the market the row was built from (public facts: city, state, network, number and call sign), never from
/// the parser.
enum LiveTVRegionRows {
    struct Row {
        let name: String, group: String, country: String
        /// The canonical places, empty when the row serves no place.
        let expected: [String]
    }

    struct Market {
        let network: String, number: Int, sign: String, city: String, state: String, stateName: String
        /// The name shown to people, when it is not the city in title case.
        var canonical: String?

        var place: String { canonical ?? city.capitalized }
        /// The city in mixed case, as some lists write it.
        var titleCity: String { city.capitalized }
    }

    static let markets: [Market] = [
        .init(network: "ABC", number: 13, sign: "WHAM", city: "ROCHESTER", state: "NY", stateName: "NEW YORK"),
        .init(network: "NBC", number: 5, sign: "KFYR", city: "BISMARCK", state: "ND", stateName: "NORTH DAKOTA"),
        .init(network: "ABC", number: 4, sign: "KOMO", city: "SEATTLE", state: "WA", stateName: "WASHINGTON"),
        .init(network: "NBC", number: 9, sign: "KUSA", city: "DENVER", state: "CO", stateName: "COLORADO"),
        .init(network: "FOX", number: 5, sign: "WAGA", city: "ATLANTA", state: "GA", stateName: "GEORGIA"),
        .init(network: "NBC", number: 2, sign: "KPRC", city: "HOUSTON", state: "TX", stateName: "TEXAS"),
        .init(network: "ABC", number: 5, sign: "WCVB", city: "BOSTON", state: "MA", stateName: "MASSACHUSETTS"),
        .init(network: "FOX", number: 32, sign: "WFLD", city: "CHICAGO", state: "IL", stateName: "ILLINOIS"),
        .init(network: "CBS", number: 5, sign: "KPIX", city: "SAN FRANCISCO", state: "CA", stateName: "CALIFORNIA"),
        .init(network: "NBC", number: 11, sign: "WBAL", city: "BALTIMORE", state: "MD", stateName: "MARYLAND"),
        .init(network: "NBC", number: 11, sign: "KARE", city: "MINNEAPOLIS", state: "MN", stateName: "MINNESOTA"),
        .init(network: "NBC", number: 41, sign: "KSHB", city: "KANSAS CITY", state: "MO", stateName: "MISSOURI"),
        .init(network: "CBS", number: 5, sign: "WTVF", city: "NASHVILLE", state: "TN", stateName: "TENNESSEE"),
        .init(network: "ABC", number: 4, sign: "KTVX", city: "SALT LAKE CITY", state: "UT", stateName: "UTAH"),
        .init(network: "CBS", number: 13, sign: "KRQE", city: "ALBUQUERQUE", state: "NM", stateName: "NEW MEXICO"),
        .init(network: "ABC", number: 12, sign: "WISN", city: "MILWAUKEE", state: "WI", stateName: "WISCONSIN"),
        .init(network: "ABC", number: 7, sign: "KETV", city: "OMAHA", state: "NE", stateName: "NEBRASKA"),
        .init(network: "ABC", number: 8, sign: "KTUL", city: "TULSA", state: "OK", stateName: "OKLAHOMA"),
        .init(network: "CBS", number: 8, sign: "KCCI", city: "DES MOINES", state: "IA", stateName: "IOWA"),
        .init(network: "CBS", number: 11, sign: "KELO", city: "SIOUX FALLS", state: "SD", stateName: "SOUTH DAKOTA"),
        .init(network: "FOX", number: 8, sign: "WVUE", city: "NEW ORLEANS", state: "LA", stateName: "LOUISIANA"),
        .init(network: "NBC", number: 5, sign: "WRAL", city: "RALEIGH", state: "NC", stateName: "NORTH CAROLINA"),
        .init(network: "CBS", number: 5, sign: "WCSC", city: "CHARLESTON", state: "SC", stateName: "SOUTH CAROLINA"),
        .init(network: "CBS", number: 3, sign: "WTKR", city: "NORFOLK", state: "VA", stateName: "VIRGINIA"),
        .init(network: "CBS", number: 32, sign: "WLKY", city: "LOUISVILLE", state: "KY", stateName: "KENTUCKY"),
        .init(network: "NBC", number: 7, sign: "KTVB", city: "BOISE", state: "ID", stateName: "IDAHO"),
        .init(network: "NBC", number: 2, sign: "KTUU", city: "ANCHORAGE", state: "AK", stateName: "ALASKA"),
        .init(network: "FOX", number: 2, sign: "KHON", city: "HONOLULU", state: "HI", stateName: "HAWAII"),
        .init(network: "FOX", number: 5, sign: "KVVU", city: "LAS VEGAS", state: "NV", stateName: "NEVADA"),
        .init(network: "NBC", number: 13, sign: "WTHR", city: "INDIANAPOLIS", state: "IN", stateName: "INDIANA"),
        .init(network: "CBS", number: 10, sign: "WBNS", city: "COLUMBUS", state: "OH", stateName: "OHIO"),
        .init(network: "ABC", number: 6, sign: "WPVI", city: "PHILADELPHIA", state: "PA", stateName: "PENNSYLVANIA"),
        .init(network: "ABC", number: 2, sign: "KATU", city: "PORTLAND", state: "OR", stateName: "OREGON"),
        .init(network: "ABC", number: 9, sign: "WMUR", city: "MANCHESTER", state: "NH", stateName: "NEW HAMPSHIRE"),
        .init(network: "CBS", number: 3, sign: "WFSB", city: "HARTFORD", state: "CT", stateName: "CONNECTICUT"),
        .init(network: "CBS", number: 12, sign: "WPRI", city: "PROVIDENCE", state: "RI", stateName: "RHODE ISLAND"),
        .init(network: "CBS", number: 5, sign: "WKRG", city: "MOBILE", state: "AL", stateName: "ALABAMA"),
        .init(network: "ABC", number: 7, sign: "KATV", city: "LITTLE ROCK", state: "AR", stateName: "ARKANSAS"),
        .init(network: "CBS", number: 12, sign: "KWCH", city: "WICHITA", state: "KS", stateName: "KANSAS"),
        .init(network: "NBC", number: 3, sign: "WLBT", city: "JACKSON", state: "MS", stateName: "MISSISSIPPI"),
        .init(network: "CBS", number: 2, sign: "KTVQ", city: "BILLINGS", state: "MT", stateName: "MONTANA"),
        .init(network: "CBS", number: 3, sign: "WCAX", city: "BURLINGTON", state: "VT", stateName: "VERMONT"),
        .init(network: "CBS", number: 5, sign: "KGWN", city: "CHEYENNE", state: "WY", stateName: "WYOMING"),
        .init(network: "FOX", number: 7, sign: "WSVN", city: "MIAMI", state: "FL", stateName: "FLORIDA"),
        .init(network: "CBS", number: 5, sign: "KPHO", city: "PHOENIX", state: "AZ", stateName: "ARIZONA"),
        .init(network: "FOX", number: 2, sign: "WJBK", city: "DETROIT", state: "MI", stateName: "MICHIGAN"),
        .init(network: "FOX", number: 2, sign: "KTVI", city: "ST. LOUIS", state: "MO", stateName: "MISSOURI", canonical: "St. Louis")
    ]

    private static let local = "US| LOCAL STATIONS ᶠᴴᴰ", package = "US| PRIME ᶠᴴᴰ", tv = "US| TV ᶠᴴᴰ"

    /// One local station written in every format.
    static func rows(for m: Market) -> [Row] {
        let (net, n, sign, city, st) = (m.network, m.number, m.sign, m.city, m.state)
        var names: [(String, String)] = [
            // Network, number, call sign in brackets, city, quality.
            ("US: \(net) \(n) (\(sign)) \(city) HD", local), ("US: \(net) \(n) (\(sign)) \(city)", local),
            ("US: \(net) \(n) (\(sign)) \(city) HD ", local), ("US: \(net) (\(sign)) \(city) FHD", local),
            ("US: \(net) \(n) (\(sign)-DT2) \(city) HD", local), ("US: \(net) (\(sign)DT2) \(city) HD", local),
            ("US: \(net) \(n) (\(sign)) \(m.titleCity) (A) HD", local),
            // A relay letter and a superscript quality mark at the end.
            ("US: \(net) \(n) (\(sign)) \(city) (H) ᴿᴬᵂ", local), ("US: \(net) (\(sign)) \(city), \(st) (D) ᴿᴬᵂ", local),
            ("US: \(net) \(n) (\(sign)) \(city), \(st) (D) ᴿᴬᵂ", local), ("US: TELEMUNDO \(n) (\(sign)-LD) \(city) ᴴᴰ", local),
            // The call sign after the city and state.
            ("US: \(net) \(n) \(city) \(st) (\(sign)) HD", local), ("US: \(net) \(n) \(city) \(st) (\(sign))", local),
            ("US: \(net) \(n) \(city) HD", local),
            // The city in square brackets.
            ("US: \(net) \(n) HD [\(city)]", local), ("US: \(net) \(n) HD [\(city) \(st)]", local), ("US: \(net) HD [\(city)]", local),
            ("US: \(net) NET [\(city) \(st)]", local),
            // The city and state first.
            ("US: \(city), \(st) \(sign) \(net) \(n) (A) ᴿᴬᵂ", local), ("TV: \(city), \(st) \(sign) \(net) \(n) A3 ᴿᴬᵂ", tv),
            ("TV: \(city), \(st) \(sign) \(net) \(n) A3 HD \(city) ᶜᶦᵗʸ ᴿᴬᵂ", tv),
            ("TV: \(city), \(st) \(sign) \(net) \(n) A3 HD (D11) \(city) ᶜᶦᵗʸ ᴿᴬᵂ", tv),
            ("TV: \(net)\(n) \(city) ᶜᶦᵗʸ ᴿᴬᵂ", tv),
            // Streaming packages.
            ("PRIME: \(net) \(city) NEWS (\(sign)) ᴿᴬᵂ", package), ("PRIME: \(net) \(n) \(city) ᴿᴬᵂ", package),
            ("AT&T: \(net) \(n) LOCAL \(city) ᴿᴬᵂ", "US| AT&T ᶠᴴᴰ"), ("RK: \(sign) \(net)\(n) \(city) ᴿᴬᵂ", "US| ROKU ᶠᴴᴰ"),
            ("RK: LOCAL NOW \(city) ᴿᴬᵂ", "US| ROKU ᶠᴴᴰ"), ("US: SPECTRUM NEWS 1 \(city) ᴴᴰ", local)
        ]
        // The state spelled out only qualifies the city. "NEW YORK" and "WASHINGTON" are also cities, so that spelling is ambiguous.
        if !["NEW YORK", "WASHINGTON"].contains(m.stateName) { names.append(("US: \(net) (\(sign)) \(city) \(m.stateName)", local)) }
        return names.map { Row(name: $0.0, group: $0.1, country: "US", expected: [m.place]) }
    }

    /// A Canadian city, as written and as shown.
    static let canadianCities: [(written: String, place: String)] = [
        ("CALGARY", "Calgary"), ("EDMONTON", "Edmonton"), ("HALIFAX", "Halifax"), ("WINNIPEG", "Winnipeg"), ("REGINA", "Regina"),
        ("VANCOUVER", "Vancouver"), ("TORONTO", "Toronto"), ("MONTREAL", "Montréal"), ("MONCTON", "Moncton"), ("SASKATOON", "Saskatoon"),
        ("CHARLOTTETOWN", "Charlottetown"), ("FREDERICTON", "Fredericton"), ("KITCHENER", "Kitchener"), ("ST. JOHN'S", "St. John's")
    ]

    static func canadianRows(city: String, place: String) -> [Row] {
        let en = "CA| STATIONS EN", fr = "CA| STATIONS FR"
        let names: [(String, String)] = [
            ("CA EN: CITYTV \(city) HD", en), ("CA EN: CTV \(city) (HD)", en), ("CA EN: CBC \(city)(HD)", en),
            ("CA EN: CTV2 \(city) HD(R)", en), ("CA: GLOBAL  \(city) FHD", en), ("CA EN: GLOBAL NEWS \(city) HD", en),
            ("CA EN: CBC \(city) NEWS HD", en), ("CA: CBC \(city.capitalized)", en), ("CA FR: ICI TELE \(city) HD", fr),
            ("CA FR: ICI RADIO-CANADA TÉLÉ \(city)  HD", fr), ("PRIME: CITYTV \(city) ᴿᴬᵂ", "CA| PRIME ᶠᴴᴰ")
        ]
        return names.map { Row(name: $0.0, group: $0.1, country: "CA", expected: [place]) }
    }

    private static func us(_ name: String, _ expected: String..., group: String = local) -> Row {
        Row(name: name, group: group, country: "US", expected: expected)
    }

    private static func ca(_ name: String, _ expected: String..., group: String = "CA| STATIONS EN") -> Row {
        Row(name: name, group: group, country: "CA", expected: expected)
    }

    /// Rows that name several places, a wider region or a feed direction, and spellings of their own.
    static let singleRows: [Row] = [
        us("PRIME: ABC GREENVILLE / SPARTANBURG / ASHVILLE NEWS ᴿᴬᵂ", "Greenville", "Spartanburg", group: package),
        us("US: NBC 12 (WBOY) CLARKSBURG/WESTON (H) ᴿᴬᵂ", "Clarksburg", "Weston"),
        us("PRIME: ABC PROVIDENCE-NEW BEDFORD NEWS (WLNE) ᴿᴬᵂ", "Providence", "New Bedford", group: package),
        us("PRIME: NBC WASHINGTON DC NEWS (WRC 4) ᴿᴬᵂ", "Washington, D.C.", group: package),
        us("US: SPECTRUM NEWS 1 (CAROLINAS) - RALEIGH FHD", "Carolinas", "Raleigh"),
        us("US: SPECTRUM NEWS 1 - (KENTUCKY) LOUISVILLE FHD", "Kentucky", "Louisville"),
        us("PRIME: CBS NEWS BAY AREA ᶠᴴᴰ", "Bay Area", group: package), us("PRIME: ABC11 NORTH CAROLINA ᶠᴴᴰ", "North Carolina", group: package),
        us("US: ABC 13 FHD [HAMPTON ROADS] ", "Hampton Roads"), us("TV: A3 NEW YORK 07 WABC ABC ᶠᴴᴰ", "New York", group: tv),
        us("TV: NEW YORK, NY WNET PBS 13 A3 HD ᴿᴬᵂ", "New York", group: tv),
        us("US: DISCOVERY EAST HD", "East", group: "US| DOCUMENTARIES ᶠᴴᴰ"), us("US: SYFY (WEST) ᴿᴬᵂ", "West", group: "US| SERIES ᶠᴴᴰ"),
        us("RK: SHOWTIME WEST 2 ᴿᴬᵂ", "West", group: "US| ROKU ᶠᴴᴰ"),
        ca("CA EN: TREEHOUSE EAST HD", "East", group: "CA| CHILDREN EN"), ca("CA: SPORTSNET WEST ⁽ᴮᴷ²⁾ ᴿᴬᵂ", "West", group: "CA| SPORT ᶠᴴᴰ"),
        ca("CA EN: CTV WINNIPEGHD", "Winnipeg"), ca("CA EN: CTV2 ATLANTIC FHD", "Atlantic"),
        ca("CA FR: ICI TELE OTTAWA-GATINEAU FHD", "Ottawa", "Gatineau", group: "CA| STATIONS FR"),
        ca("CA FR: ICI TELE MANITOBA HD", "Manitoba", group: "CA| STATIONS FR"),
        ca("CA: CTV REGINA SASKATCHEWAN FHD", "Regina"), ca("CA EN: GLOBAL BC FHD", "British Columbia")
    ]

    /// Networks, services and brands: linear or streaming rows that serve no one place.
    static let nationalRows: [Row] = [
        ca("CA EN: CBC NEWS NETWORK FHD"), ca("CA: CTV NEWS"), ca("CA EN: CTV NEWS CHANNEL FHD"), ca("CA EN: CTV NEWS LIVE EVENTS 3 FHD"),
        ca("CA EN: OMNI 2 FHD"), ca("CA: TSN 3 ⁽ᴮᴷ⁾ ᴴᴰ"), ca("CA FR: TSN/RDS EXTRA 9"), ca("CA EN: SPORTSNET 360 FHD"), ca("CA EN: BNN HD (R) BACKUP"),
        ca("CA: CTV Sci-Fi Channel"), ca("PRIME: CITYNEWS LIVE 24/7 ᴿᴬᵂ", group: "CA| PRIME ᶠᴴᴰ"), ca("CA FR: TELE QUEBEC FHD"), ca("CA FR: TV 5 QUÉBEC FHD"),
        ca("CA: BBC EARTH CANADA"), us("US: C-SPAN 2 HD"), us("US: MADISON SQUARE GARDEN HD", group: "US| SPORT ᶠᴴᴰ")
    ]

    /// Rows that name a place without serving one: teams, games, shows and films. `teams` are public team names.
    static let unplacedRows: [Row] = {
        let teams = ["PHOENIX SUNS", "CHICAGO BULLS", "SEATTLE STORM", "HOUSTON ASTROS", "TORONTO RAPTORS", "DALLAS STARS", "ATLANTA BRAVES"]
        let shows = ["BOSTON COMMON", "CHICAGO HOPE", "DALLAS", "LAS VEGAS", "MIAMI VICE", "THE STREETS OF SAN FRANCISCO", "WKRP IN CINCINNATI"]
        let games = [("Boston College", "Houston"), ("Portland", "Memphis"), ("Denver", "Omaha"), ("Milwaukee", "Cleveland State")]
        var rows = teams.map { us("AT&T: \($0) ᴿᴬᵂ", group: "US| AT&T ᶠᴴᴰ") }
        for show in shows {
            rows += [us("24/7: \(show)", group: "US| 24/7 CLASSICS ᶠᴴᴰ"), us("US: \(show) 4K", group: "US| CINEMA TV SHOWS ᶠᴴᴰ"),
                     us("US: \(show)", group: "US| NETFLIX ON AIR ᶠᴴᴰ")]
        }
        for (slot, (home, away)) in games.enumerated() {
            let n = 101 + slot, title = "\(home) vs. \(away)"
            rows += [
                us("US (ESPN+ \(n)) | ESPN+: \(title) (\(title)) (2026-11-17 19:00:00)", group: "US| ESPN+ EVENTS PPV"),
                us("(Apple) (MLS) \(n) |  \(title)  (2026-11-19 19:25:00)", group: "US| MLS EVENTS PPV"),
                us("(US) (BTN+ \(n)) | Basketball (W): \(home) at \(away) (2026-11-17 18:50:00)", group: "US| BTN+ EVENTS PPV"),
                us("AU (STAN \(n)) | \(home) v \(away) (2026-11-17 18:50:00)", group: "AU| STAN EVENTS PPV"),
                us("ENDED | \(title.uppercased()) | Mon 16 Nov 20:00 EST (US) | 8K EXCLUSIVE | US: ESPN+ PPV \(n)", group: "US| ESPN+ EVENTS PPV"),
                us("NEXT | NHL \(home.uppercased()) - \(away.uppercased()) | Mon 16 Nov 21:35 EST (US)", group: "US| NHL EVENTS PPV"),
                us("Flo (FLSP) \(n): 2025 \(home) vs \(away) - Womens - 22/10 19:00", group: "US| FLO EVENTS PPV"),
                ca("CBC \(slot + 1): sports|\(home) vs \(away) - 19/10 16:00", group: "CA| CBC EVENTS PPV")
            ]
            for sport in ["flohockey", "flohoops", "floswimming", "flowrestling", "flofootball", "floracing", "varsity"] {
                rows.append(us("\(sport): 2026 \(title) (2026-11-18 22:00:00)", group: "US| FLO EVENTS PPV"))
            }
        }
        rows += [us("US: CINEMANIA HOLLYWOOD 3 4K", group: "US| CINEMANIA ᶠᴴᴰ"), us("PRIME: LADY OF LEBANON ᴿᴬᵂ", group: package)]
        return rows
    }()

    static let all: [Row] = markets.flatMap(rows(for:)) + canadianCities.flatMap { canadianRows(city: $0.written, place: $0.place) }
        + singleRows + nationalRows + unplacedRows
}
