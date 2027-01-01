import XCTest
import SportsCore

/// The soccer fixtures in two columns.
final class SoccerFixtureCellTests: XCTestCase {
    private func group(_ key: String, _ ids: String..., isStarred: Bool = false) throws -> SoccerLeagueGroup {
        SoccerLeagueGroup(
            league: try XCTUnwrap(SportsLeague.league(forKey: key)), isStarred: isStarred,
            games: ids.map {
                SportsGame(
                    id: $0, eventID: $0, leagueKey: key, title: $0, start: Date(timeIntervalSince1970: 0), state: .scheduled
                )
            }
        )
    }

    /// Row by row: a heading as its league's key with a star, a game as its id, a blank as "-".
    private func rows(_ cells: [SoccerFixtureCell]) -> [[String]] {
        let texts = cells.map { cell in
            switch cell.content {
            case .heading(let league, let isStarred): return (isStarred ? "*" : "") + league.key
            case .game(let game): return game.id
            case .blank: return "-"
            }
        }
        return stride(from: 0, to: texts.count, by: 2).map { Array(texts[$0..<min($0 + 2, texts.count)]) }
    }

    func testTwoLeaguesStandSideBySide() throws {
        let cells = [
            try group("soccer/eng.1", "a1", "a2", "a3", isStarred: true), try group("soccer/esp.1", "b1"),
            try group("soccer/ita.1", "c1"), try group("soccer/ger.1", "d1", "d2"),
        ].sideBySide()
        XCTAssertEqual(rows(cells), [
            ["*soccer/eng.1", "soccer/esp.1"], ["a1", "b1"], ["a2", "-"], ["a3", "-"],
            ["soccer/ita.1", "soccer/ger.1"], ["c1", "d1"], ["-", "d2"],
        ])
    }

    func testALeagueWithoutANeighbourKeepsItsColumn() throws {
        let cells = [try group("soccer/eng.1", "a1", "a2")].sideBySide()
        XCTAssertEqual(rows(cells), [["soccer/eng.1", "-"], ["a1", "-"], ["a2", "-"]])
        XCTAssertEqual([SoccerLeagueGroup]().sideBySide(), [])
    }

    func testEveryCellHasItsOwnIDAndAGameKeepsIt() throws {
        let english = try group("soccer/eng.1", "a1", "a2"), spanish = try group("soccer/esp.1", "b1")
        let italian = try group("soccer/ita.1", "c1", "c2")
        let before = [english, spanish, italian].sideBySide(), after = [italian, english, spanish].sideBySide()
        for cells in [before, after] { XCTAssertEqual(Set(cells.map(\.id)).count, cells.count) }
        func games(_ cells: [SoccerFixtureCell]) -> [String: String] {
            var ids: [String: String] = [:]
            for cell in cells { if case .game(let game) = cell.content { ids[game.id] = cell.id } }
            return ids
        }
        XCTAssertEqual(games(before), ["a1": "a1", "a2": "a2", "b1": "b1", "c1": "c1", "c2": "c2"])
        XCTAssertEqual(games(after), games(before))
        XCTAssertEqual([english, spanish, italian].sideBySide().map(\.id), before.map(\.id))
    }
}
