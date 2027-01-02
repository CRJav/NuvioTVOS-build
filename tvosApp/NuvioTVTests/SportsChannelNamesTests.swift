import SportsCore
import XCTest
@testable import NuvioTV

/// No score in a channel's name while scores are hidden. All teams are made up.
final class SportsChannelNamesTests: XCTestCase {
    private func team(_ place: String, _ nickname: String, _ abbreviation: String) -> SportsCompetitor {
        SportsCompetitor(
            teamID: nickname, name: "\(place) \(nickname)", shortName: nickname, abbreviation: abbreviation, isHome: false, location: place
        )
    }

    private var game: SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: Date(timeIntervalSince1970: 0),
            state: .finished, competitors: [team("Springfield", "Otters", "SPO"), team("Shelbyville", "Herons", "SHH")]
        )
    }

    private func channel(_ name: String) -> IPTVBaseChannel {
        IPTVBaseChannel(
            id: "c", sourceID: UUID(), sourceName: "Alpha", rawChannelID: "8", name: name, logoURL: nil, group: "", category: "",
            guideID: nil, brandColorIndex: 0, logoText: String(name.prefix(3)).uppercased(), streamURL: nil
        )
    }

    private func names(showsAll: Bool = false, shown: Set<String> = [], game: SportsGame? = nil) -> SportsChannelNames {
        SportsChannelNames(
            game: game, visibility: SportsScoreVisibility(showsAllScores: showsAll, shownGameIDs: shown), displayed: { $0.name }
        )
    }

    func testHiddenScoresAreNotInTheName() {
        XCTAssertEqual(names().name(of: channel("LIVE 21-14 | Otters at Herons")), "LIVE | Otters at Herons")
        XCTAssertEqual(names(game: game).name(of: channel("NFL 21 Otters 14 Herons")), "NFL Otters Herons")
        XCTAssertEqual(names(game: game).name(of: channel("ESPN 8: Otters at Herons")), "ESPN 8: Otters at Herons")
    }

    func testWithAllScoresShownTheNameIsAsItWas() {
        let channel = channel("21-14  | Otters")
        XCTAssertEqual(names(showsAll: true, game: game).name(of: channel), "21-14  | Otters")
        XCTAssertEqual(names(showsAll: true, game: game).initials(of: channel), "21-")
    }

    func testTheFinalScoreOfOneGameDoesNotShowTheNames() {
        XCTAssertEqual(names(shown: [game.id], game: game).name(of: channel("Otters 21-14 Herons")), "Otters Herons")
    }

    func testANameOfOnlyAScoreIsTheProviders() {
        XCTAssertEqual(names().name(of: channel("21-14")), "Alpha")
        XCTAssertEqual(names().initials(of: channel("21-14")), "ALP")
        XCTAssertEqual(names().name(of: channel("")), "Alpha")
    }

    func testTheInitialsAreThoseOfTheShownName() {
        XCTAssertEqual(names().initials(of: channel("21-14 | Otters")), "OTT")
        XCTAssertEqual(names().initials(of: channel("7 Otters")), "7 O")
    }

    func testTheTitleOfTheRecordingThatIsThere() {
        func prompt(_ title: String?) -> LiveTVGlassRecordingCenter.DuplicatePrompt {
            LiveTVGlassRecordingCenter.DuplicatePrompt(
                request: LiveTVGlassDvrScheduleRequest(channelId: 8, startEpochMs: 1, endEpochMs: 2, programme: nil),
                existing: LiveTVGlassDvrRecording(
                    id: 3, channelId: 8, startEpochMs: 4, endEpochMs: 5, status: .recording, title: title, subTitle: "s",
                    description: "d", fileUrl: "u", filePath: "p", programmeEndEpochMs: 6
                ),
                canExtend: true
            )
        }
        XCTAssertEqual(names().question(prompt("NFL: Otters 21, Herons 14")), prompt("NFL: Otters, Herons"))
        XCTAssertEqual(names(showsAll: true).question(prompt("NFL: Otters 21, Herons 14")), prompt("NFL: Otters 21, Herons 14"))
        XCTAssertEqual(names().question(prompt("Otters at Herons")), prompt("Otters at Herons"))
        XCTAssertEqual(names().question(prompt(nil)), prompt(nil))
    }
}
