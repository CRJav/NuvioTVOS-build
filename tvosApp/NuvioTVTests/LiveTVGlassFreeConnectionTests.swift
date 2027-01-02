import XCTest
@testable import NuvioTV

/// 2.6.1 T5: may this provider open one more stream?
@MainActor
final class LiveTVGlassFreeConnectionTests: XCTestCase {
    private typealias Check = LiveTVGlassFreeConnection

    private func free(_ active: Int?, _ max: Int?, staying: Int = 0, ending: Int = 0) -> Bool {
        Check.isFree(Check.Count(active: active, max: max), own: Check.OwnStreams(staying: staying, ending: ending))
    }

    func testAnUnknownCountGoesAhead() {
        XCTAssertTrue(Check.isFree(nil, own: Check.OwnStreams(staying: 5)))
        XCTAssertTrue(free(nil, 2, staying: 5))
        XCTAssertTrue(free(9, nil))
        XCTAssertTrue(free(9, 0))
    }

    func testTheCountDecides() {
        XCTAssertTrue(free(1, 2))
        XCTAssertFalse(free(2, 2))
        XCTAssertFalse(free(3, 2))
    }

    /// The first pick's tile is still opening: the provider counts one stream, we have two tiles.
    func testTwoQuickPicksCannotPassTogether() {
        XCTAssertTrue(free(1, 2, staying: 1))
        XCTAssertFalse(free(1, 2, staying: 2))
    }

    /// The old tile of a Replace, or the guide's preview, gives its connection back.
    func testWhatTheChangeEndsIsTakenOff() {
        XCTAssertTrue(free(1, 1, ending: 1))
        XCTAssertTrue(free(3, 3, staying: 2, ending: 1))
        XCTAssertFalse(free(4, 3, staying: 2, ending: 1))
    }

    /// The preview is counted, a tile still opening is not: taking the preview off must not hide the tiles.
    func testTheTilesThatStayAreCountedAfterTakingOff() {
        XCTAssertFalse(free(2, 2, staying: 2, ending: 1))
    }

    private func decide(
        _ first: Check.Count?, then second: Check.Count?, own: [Check.OwnStreams]
    ) async -> (free: Bool, reads: Int, lines: [String]) {
        var reads = 0
        var lines: [String] = []
        var asked = 0
        let answer = await Check.mayOpen(
            first: first,
            own: {
                asked += 1
                return own[min(asked, own.count) - 1]
            },
            readAgain: {
                reads += 1
                return second
            },
            log: { lines.append($0) }
        )
        return (answer, reads, lines)
    }

    func testAFreeConnectionIsNotAskedTwice() async {
        let result = await decide(Check.Count(active: 1, max: 2), then: nil, own: [Check.OwnStreams(staying: 1)])
        XCTAssertTrue(result.free)
        XCTAssertEqual(result.reads, 0)
        XCTAssertEqual(result.lines, ["connections active=1 max=2 staying=1 ending=0 free=yes"])
    }

    /// A stream just closed is still counted the first time.
    func testBeforeARefusalTheCountIsReadOnceMore() async {
        let own = [Check.OwnStreams(staying: 1)]
        let gone = await decide(Check.Count(active: 2, max: 2), then: Check.Count(active: 1, max: 2), own: own)
        XCTAssertTrue(gone.free)
        XCTAssertEqual(gone.reads, 1)
        let full = await decide(Check.Count(active: 2, max: 2), then: Check.Count(active: 2, max: 2), own: own)
        XCTAssertFalse(full.free)
        XCTAssertEqual(full.reads, 1)
        XCTAssertEqual(full.lines, [
            "connections active=2 max=2 staying=1 ending=0 again active=2 max=2 staying=1 ending=0 free=no"
        ])
    }

    func testNoSecondAnswerGoesAhead() async {
        let result = await decide(Check.Count(active: 2, max: 2), then: nil, own: [Check.OwnStreams()])
        XCTAssertTrue(result.free)
        XCTAssertEqual(result.lines, [
            "connections active=2 max=2 staying=0 ending=0 again active=- max=- staying=0 ending=0 free=yes"
        ])
    }

    /// A tile added during the wait counts.
    func testOurOwnStreamsAreReadAgainToo() async {
        let result = await decide(
            Check.Count(active: 2, max: 2), then: Check.Count(active: 1, max: 2),
            own: [Check.OwnStreams(staying: 1), Check.OwnStreams(staying: 2)]
        )
        XCTAssertFalse(result.free)
    }
}
