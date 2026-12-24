import XCTest
@testable import NuvioTV

/// Device check 5 new fault 2 (2.4 T79): where a recording's title comes from. "This program" sends the guide's
/// programme; a timed choice sends none, and Dispatcharr then names the recording itself only when one guide programme
/// covers at least 80% of it. The app shows that title when there is one, else "<channel> recording".
final class LiveTVGlassRecordingTitleTests: XCTestCase {
    private typealias Center = LiveTVGlassRecordingCenter
    private let now: Int64 = 1_800_000_000_000
    private var current: LiveTVGlassDvrProgrammeInfo {
        LiveTVGlassDvrProgrammeInfo(
            title: "Test Show", subTitle: nil, description: nil,
            startEpochMs: now - 10 * 60_000, stopEpochMs: now + 20 * 60_000, tvgId: nil
        )
    }

    private func body(_ option: Center.DvrRecordOption) throws -> [String: Any] {
        LiveTVGlassDvrClient.scheduleBody(try XCTUnwrap(Center.buildDvrRecordRequest(
            option: option, channelId: 7, nowEpochMs: now, current: current
        )))
    }

    func testThisProgramSendsTheTitle() throws {
        for option in [Center.DvrRecordOption.thisProgram, .thisProgramPlus1H] {
            let props = try XCTUnwrap(try body(option)["custom_properties"] as? [String: Any])
            let program = try XCTUnwrap(props["program"] as? [String: Any])
            XCTAssertEqual(program["title"] as? String, "Test Show")
        }
    }

    func testTimedChoicesSendNoProgramme() throws {
        for option in [Center.DvrRecordOption.next30Min, .next1H, .next2H, .untilProgramEnds] {
            XCTAssertNil(try body(option)["custom_properties"])
        }
    }

    func testTitleIsReadWhereDispatcharrWritesIt() throws {
        let filled = try XCTUnwrap(recording(["status": "recording", "program": ["id": 5, "title": "Test Show"]]))
        XCTAssertEqual(filled.title, "Test Show")
        // Filled from the guide without times: still a timed recording for "+1 h".
        XCTAssertNil(filled.programmeEndEpochMs)
    }

    func testNoTitleWhenDispatcharrFoundNoProgramme() throws {
        XCTAssertNil(try XCTUnwrap(recording(["status": "recording"])).title)
        XCTAssertNil(try XCTUnwrap(recording(["status": "scheduled", "program": ["title": " "]])).title)
    }

    private func recording(_ properties: [String: Any]) -> LiveTVGlassDvrRecording? {
        LiveTVGlassDvrClient.recording(from: [
            "id": 1, "channel": 7, "start_time": "2027-01-15T08:00:00Z", "end_time": "2027-01-15T09:00:00Z",
            "custom_properties": properties
        ])
    }
}
