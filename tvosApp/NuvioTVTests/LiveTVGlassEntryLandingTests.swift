import XCTest
@testable import NuvioTV

/// Device check 5 new fault 3: the highlight after choosing a folder. The rules only; the focus move needs the TV.
final class LiveTVGlassEntryLandingTests: XCTestCase {
    private typealias Landing = LiveTVGlassEntryLanding

    func testAClaimThatFellIntoTheTopBarIsMadeAgainUntilItLands() {
        var landing = Landing()
        XCTAssertEqual(landing.step(focus: .topBar, field: .target, claimPending: false, blocked: false), .wait)
        XCTAssertEqual(landing.step(focus: .topBar, field: .target, claimPending: false, blocked: false), .claimAgain)
        XCTAssertEqual(landing.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .wait)
        XCTAssertEqual(landing.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .claimAgain)
        XCTAssertEqual(landing.step(focus: .elsewhere, field: .target, claimPending: false, blocked: false), .wait)
        XCTAssertEqual(landing.step(focus: .elsewhere, field: .target, claimPending: false, blocked: false), .landed)
        XCTAssertEqual(landing.claimsAgain, 2)
    }

    func testAClaimThatLandsAtOnceIsNeverRepeated() {
        var landing = Landing()
        XCTAssertEqual(landing.step(focus: .elsewhere, field: .target, claimPending: false, blocked: false), .wait)
        XCTAssertEqual(landing.step(focus: .elsewhere, field: .target, claimPending: false, blocked: false), .landed)
        XCTAssertEqual(landing.claimsAgain, 0)
    }

    func testAGuideNotDrawnYetIsWaitedFor() {
        var landing = Landing()
        for _ in 0..<5 {
            XCTAssertEqual(landing.step(focus: .topBar, field: .none, claimPending: true, blocked: false), .wait)
        }
        XCTAssertEqual(landing.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .claimAgain)
    }

    func testTheViewersOwnMoveAnOpenMenuAndTheBarHoldStandDown() {
        var moved = Landing()
        XCTAssertEqual(moved.step(focus: .elsewhere, field: .other, claimPending: false, blocked: false), .standDown)
        var blocked = Landing()
        XCTAssertEqual(blocked.step(focus: .topBar, field: .none, claimPending: false, blocked: true), .standDown)
    }

    /// Review 13, 7: a Menu just after the return to the guide, before the claim was seen to land.
    func testAKeyPressEndsTheChecksBeforeTheClaimLanded() {
        var atOnce = Landing()
        XCTAssertEqual(
            atOnce.step(focus: .topBar, field: .none, claimPending: false, blocked: false, viewerPressed: true),
            .viewerPressed
        )
        var seenOnce = Landing()
        XCTAssertEqual(
            seenOnce.step(focus: .elsewhere, field: .target, claimPending: false, blocked: false, viewerPressed: false),
            .wait
        )
        XCTAssertEqual(
            seenOnce.step(focus: .topBar, field: .none, claimPending: false, blocked: false, viewerPressed: true),
            .viewerPressed
        )
        XCTAssertEqual(seenOnce.claimsAgain, 0)
    }

    func testAKeyPressEndsTheChecksWhileAClaimIsRepeatedOrPending() {
        var repeating = Landing()
        XCTAssertEqual(repeating.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .wait)
        XCTAssertEqual(repeating.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .claimAgain)
        XCTAssertEqual(
            repeating.step(focus: .topBar, field: .none, claimPending: true, blocked: false, viewerPressed: true),
            .viewerPressed
        )
        XCTAssertEqual(repeating.claimsAgain, 1)
    }

    @MainActor
    func testOnlyKeysThatMoveTheHighlightCount() {
        XCTAssertTrue(LiveTVGlassEntryKeys.pressTypes.contains(.menu))
        XCTAssertTrue(LiveTVGlassEntryKeys.pressTypes.contains(.upArrow))
        XCTAssertFalse(LiveTVGlassEntryKeys.pressTypes.contains(.select)) // choosing the folder is what makes the claim
        XCTAssertFalse(LiveTVGlassEntryKeys.pressTypes.contains(.playPause))
    }

    func testTheChecksEnd() {
        var landing = Landing()
        for _ in 0..<Landing.maxChecks {
            XCTAssertNotEqual(landing.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .standDown)
        }
        XCTAssertEqual(landing.step(focus: .topBar, field: .none, claimPending: false, blocked: false), .standDown)
    }

    func testALateGuideWaitsOnlyForAViewerWhoWentToTheBar() {
        XCTAssertTrue(Landing.arrivalWaits(focusInTopBar: true, screenHadFocus: true, claimOpen: false))
        XCTAssertFalse(Landing.arrivalWaits(focusInTopBar: true, screenHadFocus: true, claimOpen: true))
        XCTAssertFalse(Landing.arrivalWaits(focusInTopBar: true, screenHadFocus: false, claimOpen: false))
        XCTAssertFalse(Landing.arrivalWaits(focusInTopBar: false, screenHadFocus: true, claimOpen: false))
    }
}
