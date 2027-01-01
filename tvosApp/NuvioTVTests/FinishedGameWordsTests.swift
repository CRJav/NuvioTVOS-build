import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T13: the words of a finished game's window, and the name its films get in the player. Not named `Sports…`, as
/// `MyTeamsSpokenTests`.
final class FinishedGameWordsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_795_291_200)

    private var game: SportsGame {
        SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "Otters at Herons", start: start, state: .finished,
            statusDetail: "Final/OT",
            competitors: [
                SportsCompetitor(teamID: "3", name: "Rivertown Otters", shortName: "Otters", isHome: false, score: "23", winner: true),
                SportsCompetitor(teamID: "26", name: "Lakeside Herons", shortName: "Herons", isHome: true, score: "17", winner: false),
            ],
            broadcasts: ["ESPN"]
        )
    }

    private var race: SportsGame {
        SportsGame(
            id: "2", eventID: "2", leagueKey: "racing/f1", title: "Harbour Grand Prix", start: start, state: .finished,
            sessionCode: "Qual"
        )
    }

    private func words(_ game: SportsGame, showsAll: Bool = false, shown: Set<String> = []) -> String {
        SportsWords.ended(game, visibility: SportsScoreVisibility(showsAllScores: showsAll, shownGameIDs: shown))
    }

    func testTheScoreIsInTheLineOnlyWhenItMayBeSeen() {
        let hidden = "Rivertown Otters at Lakeside Herons has ended"
        XCTAssertEqual(words(game), hidden)
        XCTAssertEqual(words(game, shown: ["other"]), hidden)
        XCTAssertTrue(words(game, shown: ["1"]).hasPrefix(hidden + " — "))
        for score in ["23", "17"] {
            XCTAssertTrue(words(game, shown: ["1"]).contains(score))
            XCTAssertTrue(words(game, showsAll: true).contains(score))
        }
    }

    func testARaceKeepsItsTitleAndSession() {
        XCTAssertEqual(words(race, showsAll: true), "Harbour Grand Prix · Qualifying has ended")
        XCTAssertEqual(SportsWords.filmTitle(of: race), "Harbour Grand Prix · Qualifying · " + SportsWords.date(of: race))
    }

    /// A recording, a replay and a play from start, each on a channel whose guide gives the score away.
    private func choices() throws -> [SportsEndedChoice] {
        let source = UUID()
        let channel = IPTVBaseChannel(
            id: "c", sourceID: source, sourceName: "P", rawChannelID: "8", name: "Channel Eight", logoURL: nil, group: "",
            category: "", guideID: nil, brandColorIndex: 0, logoText: "", streamURL: nil,
            catchupInfo: IPTVCatchupInfo(mode: .xtream, days: 3)
        )
        let option = SportsChannelOption(
            match: SportsChannelMatch(
                key: "8", providerID: source.uuidString, channelName: channel.name, reasons: [.guide], score: 1, network: "ESPN"
            ),
            providerName: "P",
            programme: IPTVProgramme(channelID: "c", title: "Otters win 23-17", start: start, end: start.addingTimeInterval(7200)),
            channel: channel
        )
        let found = try XCTUnwrap(SportsPlayFromStart(game: game, options: [option], now: start.addingTimeInterval(20_000)))
        return [
            .recording(SportsRecording(
                id: 7, channelID: 8, start: start, end: start.addingTimeInterval(7200), status: .completed, path: "/a/7/file/"
            )),
            .replay(SportsReplay(sourceID: source, streamID: "9", containerExtension: "mkv")),
            .playFromStart(found),
        ]
    }

    func testTheThreeFilmsHaveTheSameNameAndNoOtherText() throws {
        let title = SportsWords.filmTitle(of: game)
        XCTAssertEqual(title, "Rivertown Otters at Lakeside Herons · " + SportsWords.date(of: game))
        XCTAssertTrue(SportsWords.date(of: game).contains("2026"))

        let url = try XCTUnwrap(URL(string: "http://192.0.2.1/film"))
        let titles = try choices().map { choice -> String in
            switch choice {
            case .recording(let found): return SportsFilm.recording(found, title: title, url: url, headers: [:]).title
            case .replay(let found): return SportsFilm.replay(found, title: title, url: url, headers: [:], places: nil).title
            case .playFromStart(let found): return SportsFilm.playFromStart(found, title: title, url: url, headers: [:]).title
            }
        }
        XCTAssertEqual(titles, [title, title, title])
    }

    func testTheRowsNameNothingButTheChannel() throws {
        XCTAssertEqual(
            try choices().map { SportsWords.text(for: $0, channelName: { $0.name }) },
            ["Watch recording", "Watch replay", "Play from start (Channel Eight)"]
        )
    }
}
