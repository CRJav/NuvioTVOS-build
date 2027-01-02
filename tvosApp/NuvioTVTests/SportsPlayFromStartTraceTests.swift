import XCTest
@testable import NuvioTV

/// 2.6.1 T4.1: one outcome line per open of a play from start, the words for a programme the provider does not have, and the
/// position line.
@MainActor
final class SportsPlayFromStartTraceTests: XCTestCase {
    private let address = "http://192.0.2.10/timeshift/a/b/240/2026-12-29:01-15/7.ts"
    private let other = "http://192.0.2.10/movie/a/b/9.mkv"
    private let sent = "start=2026-12-29T01:15Z minutes=240 days=7 end="
    /// 2026-12-29 01:15 UTC.
    private let start = Date(timeIntervalSince1970: 1_798_506_900)
    private var lines: [String] = []
    private var time = 100.0

    private func trace() -> SportsPlayFromStartTrace {
        SportsPlayFromStartTrace(log: { self.lines.append($0) }, now: { self.time })
    }

    private func opened() -> SportsPlayFromStartTrace {
        let trace = trace()
        trace.made(address, start: start, end: start + 4 * 3600, offsetMinutes: 0, days: 7)
        trace.opened(address)
        return trace
    }

    func testEachOutcomeHasItsLine() {
        var trace = opened()
        time += 3.24
        trace.pictureShown(address)
        trace = opened()
        trace.failed(address, httpStatus: 404, kind: "sourceRefused")
        trace = opened()
        trace.failed(address, httpStatus: nil, kind: "sourceOpenFailed")
        trace = opened()
        XCTAssertFalse(trace.left(address))
        trace.made(nil, start: start, end: start + 4 * 3600, offsetMinutes: 0, days: 7)
        XCTAssertEqual(lines, [
            sent + "picture after=3.2s", sent + "refused http=404", sent + "failed kind=sourceOpenFailed",
            sent + "left before the picture", sent + "no address"
        ])
    }

    func testOneLinePerOpen() {
        let trace = opened()
        XCTAssertEqual(lines, [], "nothing before the outcome")
        trace.pictureShown(address)
        trace.pictureShown(address)
        trace.failed(address, httpStatus: 404, kind: "sourceRefused")
        XCTAssertTrue(trace.left(address))
        XCTAssertFalse(trace.left(address), "left once")
        XCTAssertEqual(lines, [sent + "picture after=0.0s"])
    }

    func testRetryIsANewOpen() {
        let trace = opened()
        time += 2
        trace.failed(address, httpStatus: 404, kind: "sourceRefused")
        trace.failed(address, httpStatus: nil, kind: "unknown") // the old failure, reported once more
        trace.opened(address)
        time += 5
        trace.pictureShown(address)
        XCTAssertEqual(lines, [sent + "refused http=404", sent + "picture after=5.0s"])
    }

    func testAnOpenThatNeverReachedThePlayerEndsWithTheNext() {
        let trace = opened()
        trace.made(other, start: start + 86_400, end: start + 90_000, offsetMinutes: 0, days: 3)
        XCTAssertTrue(trace.isPlayFromStart(address), "only found, not opened")
        trace.opened(other)
        trace.pictureShown(other)
        XCTAssertEqual(lines, [
            sent + "left before the picture", "start=2026-12-30T01:15Z minutes=60 days=3 end=picture after=0.0s"
        ])
    }

    func testOffsetAndMinutesAreAsSent() {
        func line(_ seconds: TimeInterval, offset: Int) -> String {
            SportsPlayFromStartTrace.line(
                .init(start: start, end: start + seconds, offsetMinutes: offset, days: 30), .noAddress
            )
        }
        XCTAssertEqual(line(4 * 3600, offset: 60), "start=2026-12-29T02:15Z minutes=240 days=30 end=no address")
        XCTAssertEqual(line(4 * 3600, offset: -90), "start=2026-12-28T23:45Z minutes=240 days=30 end=no address")
        XCTAssertEqual(line(601, offset: 0), "start=2026-12-29T01:15Z minutes=11 days=30 end=no address", "rounded up")
        XCTAssertEqual(line(5, offset: 0), "start=2026-12-29T01:15Z minutes=1 days=30 end=no address")
    }

    func testOnlyItsOwnAddressCounts() {
        let trace = trace()
        trace.opened(other) // a recording or a replay
        XCTAssertFalse(trace.isPlayFromStart(other))
        trace.made(address, start: start, end: start + 4 * 3600, offsetMinutes: 0, days: 7)
        XCTAssertFalse(trace.isPlayFromStart(address), "not opened yet")
        trace.opened(other)
        trace.opened(address)
        XCTAssertTrue(trace.isPlayFromStart(address))
        trace.pictureShown(other)
        trace.failed(other, httpStatus: 404, kind: "sourceRefused")
        XCTAssertFalse(trace.left(other))
        XCTAssertFalse(trace.takesPosition(other))
        XCTAssertEqual(lines, [])
    }

    func testOnlyA404OfThePlayFromStartHasTheWords() {
        let trace = opened()
        XCTAssertEqual(trace.notFoundSentence(address, httpStatus: 404), "The provider does not have this programme.")
        for status in [403, 410, 503, nil] { XCTAssertNil(trace.notFoundSentence(address, httpStatus: status)) }
        XCTAssertNil(trace.notFoundSentence(other, httpStatus: 404))
    }

    func testPositionIsTakenTwiceAndOnLeaving() {
        let trace = opened()
        time += 60
        XCTAssertFalse(trace.takesPosition(address), "no picture yet")
        trace.pictureShown(address)
        var taken: [Int] = []
        for second in 1...60 {
            time += 1
            if trace.takesPosition(address) { taken.append(second) }
        }
        XCTAssertEqual(taken, [10, 30])
        XCTAssertTrue(trace.left(address))
        XCTAssertFalse(trace.takesPosition(address))
    }

    func testPositionLineTakesAnyValue() {
        var position = SportsPlayFromStartTrace.Position(
            shown: 0, length: 14_400, engine: -1.5, source: .nan, engineLength: 14_400, item: .infinity, shift: 1e300,
            controllerMs: 0, controllerLengthMs: 14_400_000, isCoherent: true, isSequential: false, didRecover: false,
            backend: "aether", route: "loopback", decode: "native"
        )
        let line = SportsPlayFromStartTrace.line(position)
        XCTAssertTrue(line.hasPrefix("position shown=0.00 length=14400.00 engine=-1.50 source="), line)
        XCTAssertTrue(line.hasSuffix(
            " controllerMs=0 controllerLengthMs=14400000 coherent=true sequential=false recovered=false"
                + " backend=aether route=loopback decode=native"
        ), line)
        position = .init(shown: 12, length: 60, controllerMs: 12_000, controllerLengthMs: 60_000, isCoherent: true, backend: "mpv")
        XCTAssertEqual(SportsPlayFromStartTrace.line(position),
            "position shown=12.00 length=60.00 engine=- source=- engineLength=- item=- shift=- controllerMs=12000"
                + " controllerLengthMs=60000 coherent=true sequential=- recovered=- backend=mpv route=- decode=-")
    }

    func testNoLineHasTheAddress() {
        testEachOutcomeHasItsLine()
        XCTAssertEqual(lines.count, 5)
        for line in lines {
            for part in ["192.0.2", "http:", "timeshift", ".ts", "/"] { XCTAssertFalse(line.contains(part), line) }
        }
    }
}
