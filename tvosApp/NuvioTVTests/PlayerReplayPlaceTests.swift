import XCTest
@testable import NuvioTV

final class PlayerReplayPlaceTests: XCTestCase {
    private func time(
        seek: Double? = nil, stable: Double? = 1200, duration: Double = 7200,
        suspended: Bool = false, replacement: Bool = false, resumeDone: Bool = true
    ) -> PlayerTime? {
        PlayerReplayPlace.time(
            seekCheckpoint: seek.map { PlayerTime(current: $0, duration: duration) },
            lastStable: stable.map { PlayerTime(current: $0, duration: duration) },
            isSaveSuspended: suspended, isReplacementStream: replacement, isResumeDone: resumeDone
        )
    }

    func testOnlyAReplayFromSportsHasAKey() {
        XCTAssertEqual(SportsFilm.placeKey(ofMetaID: "sports:replay:source/42"), "source/42")
        for other in ["dvr:recording:42", "catchup:sports:42:0", "tt0000001", "iptv:42", "sports:replay:", ""] {
            XCTAssertNil(SportsFilm.placeKey(ofMetaID: other), other)
        }
        XCTAssertNil(SportsFilm.placeKey(ofMetaID: nil))
    }

    func testTheLastStableTimeCountsAndASeekBeforeIt() {
        XCTAssertEqual(time(), PlayerTime(current: 1200, duration: 7200))
        XCTAssertEqual(time(seek: 3000), PlayerTime(current: 3000, duration: 7200))
        XCTAssertNil(time(stable: nil))
        XCTAssertNil(time(stable: 0))
        XCTAssertNil(time(duration: 0))
    }

    func testNothingIsNotedWhileTheTimeIsNotTheViewers() {
        XCTAssertNil(time(resumeDone: false))
        XCTAssertNil(time(suspended: true))
        XCTAssertNil(time(replacement: true))
        XCTAssertNil(time(seek: 3000, resumeDone: false))
    }

    func testAFinishedReplayIsPassedOnSoThatTheStoreForgetsIt() {
        XCTAssertEqual(time(stable: 7200), PlayerTime(current: 7200, duration: 7200))
        XCTAssertEqual(time(seek: 7300), PlayerTime(current: 7200, duration: 7200))
    }

    func testChaptersWithoutNamesAreNumbered() {
        let named = [
            PlaybackChapter(id: 0, name: "First half", startSeconds: 0, endSeconds: 60),
            PlaybackChapter(id: 1, name: "Second half", startSeconds: 60, endSeconds: 120)
        ]
        let bare = PlaybackChapters.withoutNames(named)
        XCTAssertEqual(bare.map(\.name), ["", ""])
        XCTAssertEqual(bare.map(\.startSeconds), [0, 60])
        XCTAssertEqual(bare.map(\.endSeconds), [60, 120])
    }
}
