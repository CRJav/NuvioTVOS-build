import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T23: the words of "Record this game". Not named `Sports…`, as `MyTeamsSpokenTests`.
final class RecordGameWordsTests: XCTestCase {
    func testTheWordsAreAndroids() {
        XCTAssertEqual(SportsWords.recordThisGame, "Record this game")
        XCTAssertEqual(SportsWords.recordSearching, "Finding the channel…")
        XCTAssertEqual(SportsWords.recordNoGuide, "No guide listing found for this game yet.")
        XCTAssertEqual(SportsWords.recordChooseChannel, "More than one channel may carry this game — pick one to record.")
        XCTAssertEqual(SportsWords.recordScheduling, "Scheduling on Dispatcharr…")
        XCTAssertEqual(SportsWords.cancel, "Cancel")
    }

    func testADoubtfulChannelSaysSoUnderItsName() {
        XCTAssertEqual(SportsWords.text(for: .unclear, provider: "Alpha"), "Alpha · May be another game")
        XCTAssertEqual(SportsWords.text(for: .guide, provider: "Alpha"), "Alpha · Guide lists this game")
    }

    func testTheNoticeNamesTheChannelAsTheListDoesAndBothTimes() throws {
        let day = DateComponents(calendar: .current, year: 2026, month: 11, day: 22, hour: 13)
        let start = try XCTUnwrap(day.date)
        let end = start.addingTimeInterval(4 * 3600)
        let channel = IPTVBaseChannel(
            id: "c", sourceID: UUID(), sourceName: "P", rawChannelID: "8", name: "US: Channel Eight", logoURL: nil, group: "",
            category: "", guideID: nil, brandColorIndex: 0, logoText: "", streamURL: nil
        )
        let game = SportsGame(
            id: "1", eventID: "1", leagueKey: "football/nfl", title: "", start: start, state: .scheduled, competitors: []
        )
        let notice = SportsRecordingNotice(
            game: game, channel: channel, startEpochMs: Int64(start.timeIntervalSince1970) * 1000,
            endEpochMs: Int64(end.timeIntervalSince1970) * 1000
        )
        func words(now: Date) -> String {
            // The space before AM and PM differs between systems.
            SportsWords.text(for: notice, channelName: { _ in "Channel Eight" }, now: now)
                .replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(words(now: start), "Recording scheduled · Channel Eight · 1:00 PM – 5:00 PM")
        let dayBefore = words(now: start.addingTimeInterval(-24 * 3600))
        XCTAssertTrue(dayBefore.contains("11/22/26"), dayBefore)
    }
}
