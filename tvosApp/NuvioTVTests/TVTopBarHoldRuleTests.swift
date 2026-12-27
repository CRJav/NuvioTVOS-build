import XCTest
@testable import NuvioTV

/// 2.4.1 T21: a tab reached along the top bar keeps the highlight. The rule only; what tvOS does needs the TV.
final class TVTopBarHoldRuleTests: XCTestCase {
    private func heldRule() -> TVTopBarHoldRule {
        var rule = TVTopBarHoldRule()
        rule.noteTabChange(focus: .bar)
        return rule
    }

    func testNothingIsHeldOrLoggedWithoutATabChange() {
        var rule = TVTopBarHoldRule()
        for focus in [TVTopBarHoldRule.Focus.bar, .none, .elsewhere] {
            XCTAssertFalse(rule.isHeld(focus: focus, now: 10))
            XCTAssertNil(rule.claimLine("card", heldBack: false, focus: focus, now: 10, once: false))
        }
    }

    func testOnlyAMoveAlongTheBarHolds() {
        for focus in [TVTopBarHoldRule.Focus.none, .elsewhere] {
            var rule = TVTopBarHoldRule()
            rule.noteTabChange(focus: focus)
            XCTAssertFalse(rule.isHeld(focus: .bar, now: 10))
            XCTAssertFalse(rule.isHeld(focus: .none, now: 10))
        }
    }

    func testHeldForAsLongAsFocusIsInTheBar() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 10))
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 1000))
    }

    /// The three tries of `scheduleFocusReclaim`: at once, 0.35 s, 1.0 s. The first two stand down, the third rescues.
    func testLiveTVsTriesWithNothingFocused() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .none, now: 100))
        XCTAssertTrue(rule.isHeld(focus: .none, now: 100.35))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 101))
    }

    /// Focus lost only after the second try: the third is the first to find none and is held back; one more rescues.
    func testTheLateTryRescuesAHighlightLostBeforeLiveTVsLastTry() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 100.35))
        XCTAssertTrue(rule.isHeld(focus: .none, now: 101))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 101 + TVTopBarHoldRule.lateRetryDelay))
    }

    func testTheLateTryIsGivenOncePerTabChange() {
        var rule = heldRule()
        XCTAssertTrue(rule.takeLateRetry())
        XCTAssertFalse(rule.takeLateRetry())
        rule.noteTabChange(focus: .bar)
        XCTAssertTrue(rule.takeLateRetry())
    }

    func testAPageLeftAlongTheBarLearnsOnceThatItsClaimWasHeldBack() {
        var rule = heldRule()
        rule.noteHeldBack("homeCard")
        XCTAssertFalse(rule.takeEndedVisitHeldBack("homeCard"), "The visit is not over")
        rule.noteTabChange(focus: .bar)
        XCTAssertFalse(rule.takeEndedVisitHeldBack("homePlay"))
        XCTAssertTrue(rule.takeEndedVisitHeldBack("homeCard"))
        XCTAssertFalse(rule.takeEndedVisitHeldBack("homeCard"))
    }

    func testAPageLeftWithTheHighlightElsewhereMayAskAgain() {
        for focus in [TVTopBarHoldRule.Focus.none, .elsewhere] {
            var rule = heldRule()
            rule.noteHeldBack("homeCard")
            rule.noteTabChange(focus: focus)
            XCTAssertFalse(rule.takeEndedVisitHeldBack("homeCard"))
        }
    }

    func testTheTimeRunsFromTheFirstAskWithoutFocusNotFromTheTabChange() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 100))
        XCTAssertTrue(rule.isHeld(focus: .none, now: 105))
        XCTAssertTrue(rule.isHeld(focus: .none, now: 105.75))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 105.85))
    }

    func testFocusComingBackDoesNotStartTheTimeAgain() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .none, now: 100))
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 100.5))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 101))
        XCTAssertTrue(rule.isHeld(focus: .bar, now: 102))
    }

    func testTheNextTabChangeStartsTheTimeAgain() {
        var rule = heldRule()
        XCTAssertTrue(rule.isHeld(focus: .none, now: 100))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 101))
        rule.noteTabChange(focus: .bar)
        XCTAssertTrue(rule.isHeld(focus: .none, now: 102))
    }

    func testFocusInTheScreenIsNeverHeldAndAReleaseEndsIt() {
        var rule = heldRule()
        XCTAssertFalse(rule.isHeld(focus: .elsewhere, now: 100))
        rule.release()
        XCTAssertFalse(rule.isHeld(focus: .bar, now: 100))
        XCTAssertFalse(rule.isHeld(focus: .none, now: 100))
    }

    func testEachClaimGetsItsLineWithThePlaceOfTheFocus() {
        var rule = heldRule()
        XCTAssertEqual(
            rule.claimLine("liveReclaim", heldBack: true, focus: .bar, now: 99, once: false),
            "claim=liveReclaim heldBack focus=bar"
        )
        _ = rule.isHeld(focus: .none, now: 100)
        for _ in 0..<2 {
            XCTAssertEqual(
                rule.claimLine("liveReclaim", heldBack: true, focus: .none, now: 100.25, once: false),
                "claim=liveReclaim heldBack focus=none sinceNoFocus=0.25s"
            )
        }
    }

    func testAClaimAskedOnEveryRenderIsWrittenOncePerOutcomeAndTabChange() {
        var rule = heldRule()
        XCTAssertNotNil(rule.claimLine("homeCard", heldBack: true, focus: .none, now: 100, once: true))
        XCTAssertNil(rule.claimLine("homeCard", heldBack: true, focus: .none, now: 100.5, once: true))
        XCTAssertNotNil(rule.claimLine("homeCard", heldBack: true, focus: .bar, now: 100.5, once: true))
        XCTAssertNotNil(rule.claimLine("homeCard", heldBack: false, focus: .none, now: 101, once: true))
        rule.noteTabChange(focus: .bar)
        XCTAssertNotNil(rule.claimLine("homeCard", heldBack: true, focus: .none, now: 102, once: true))
    }
}
