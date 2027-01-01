import XCTest
@testable import CoreModels

final class LiveTVDiscontinuedChannelTests: XCTestCase {
    func testRecognizesExplicitMultilingualDiscontinuedProgrammes() {
        let cases: [(title: String, description: String?)] = [
            ("Channel No Longer Available", "This channel is no longer available."),
            ("Channel No Longer Available", nil),
            ("This channel is no longer available", nil),
            ("Channel Unavailable", nil),
            ("Channel Discontinued", nil),
            ("Channel Closed On 11 Nov", nil),
            ("Chaîne non disponible", "Cette chaîne n'est plus disponible."),
            ("Chaîne indisponible", nil),
            ("Canal non disponible", "La chaîne n'est plus disponible."),
            ("Information", "Cette chaîne ne fait plus partie des offres."),
            ("Canal no disponible", "Este canal ya no está disponible."),
            ("Canal indisponível", nil),
            ("Sender nicht mehr verfügbar", nil),
            ("Sendebetrieb eingestellt", nil),
            ("Canale non più disponibile", nil),
            ("Zender niet meer beschikbaar", nil),
            ("Конный мир (прекратил вещание 01.04.2026)", nil),
            ("Канал закрыт", nil),
            ("Schedule Notice", "This channel is no longer available in your region."),
        ]
        for entry in cases {
            XCTAssertTrue(
                LiveTVDiscontinuedChannel.isDiscontinuedProgramme(title: entry.title, description: entry.description),
                "Expected discontinued match for title=\(entry.title.debugDescription) description=\(String(describing: entry.description))"
            )
        }
    }

    func testDoesNotMatchTemporaryOffAirOrMissingMetadataOrRealShows() {
        let negatives: [(title: String, description: String?)] = [
            ("Sendepause", "Der Sendebetrieb ist vorübergehend eingestellt."),
            ("End of Transmission", "Programmes resume tomorrow morning."),
            ("Liiga: No Broadcasting", nil),
            ("Kanalpause", nil),
            ("Pausa na programação", nil),
            ("Off Air", "Sign off until 6 AM."),
            ("SIGN OFF", "Station signs off overnight."),
            ("To Be Announced", "No program information available."),
            ("Unknown show", nil),
            ("No information", nil),
            ("No title available", nil),
            ("No Program Information Available", nil),
            ("Informação Não Disponibilizada Pelo Canal", nil),
            ("..programmes coming soon", nil),
            ("Novidades em Breve", nil),
            ("Case Closed", "Detective Conan investigates a mystery."),
            ("Randall and Hopkirk (Deceased)", "Classic British detective series."),
            ("The News at Six", "Evening news broadcast."),
            ("Disney Junior Morning", "Animated episodes."),
            ("", nil),
        ]
        for entry in negatives {
            XCTAssertFalse(
                LiveTVDiscontinuedChannel.isDiscontinuedProgramme(title: entry.title, description: entry.description),
                "Unexpected discontinued match for title=\(entry.title.debugDescription) description=\(String(describing: entry.description))"
            )
        }
    }

    func testDetectsDiscontinuedChannelNamesAcrossProviderPrefixes() {
        let discontinuedNames = [
            "Channel No Longer Available",
            "CA: Channel No Longer Available",
            "CA EN: Channel No Longer Available HD",
            "UK| Channel Closed",
            "FR: Chaîne non disponible",
        ]
        for name in discontinuedNames {
            XCTAssertTrue(LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name), name)
        }

        let liveNames = [
            "CA: Family Channel East",
            "CA EN: DISNEY JUNIOR",
            "CA: Discovery Channel HD",
            "FR: Canal+",
            "US: News Channel 8",
            "CA: CBC Toronto",
        ]
        for name in liveNames {
            XCTAssertFalse(LiveTVDiscontinuedChannel.isDiscontinuedChannelName(name), name)
        }
    }
}
