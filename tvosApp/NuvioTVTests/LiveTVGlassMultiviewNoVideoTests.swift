import XCTest
@testable import NuvioTV

/// Device check 5 new fault 4 (2.4 T77): a Multiview tile whose channel sends no video says so; "This TV can't play
/// another channel at once" is kept for a decoder limit, and a refused tile keeps the busy words.
final class LiveTVGlassMultiviewNoVideoTests: XCTestCase {
    private typealias Rules = LiveTVGlassMultiviewFailureRules

    private func infers(
        reconnectAwaited: Bool = false, drewBefore: Bool = false, sourceHasVideo: Bool, otherTileDraws: Bool = true
    ) -> Bool {
        Rules.infersDecoderLimit(
            reconnectAwaited: reconnectAwaited, drewBefore: drewBefore,
            sourceHasVideo: sourceHasVideo, otherTileDraws: otherTileDraws
        )
    }

    private func text(
        liveStatus: LiveTVGlassMultiviewTileLiveStatus, httpStatus: Int? = nil, decoderError: Bool = false, failed: Bool
    ) -> LiveTVGlassMultiviewTileText? {
        LiveTVGlassMultiviewTileText.choose(
            urlMissing: false, liveStatus: liveStatus, drewPicture: false, slowRetry: false,
            httpStatus: httpStatus, decoderError: decoderError, failed: failed
        )
    }

    /// Fails with the rule before T77, which did not ask whether the stream had video.
    func testChannelWithNoVideoBesideAPlayingTileIsNotADecoderLimit() {
        XCTAssertFalse(infers(sourceHasVideo: false))
        // The counted tries end in a scheduled retry: the channel's own words.
        let status = LiveTVGlassMultiviewRescueRules.giveUpStatus(
            retryScheduled: LiveTVGlassMultiviewRescueRules.retryLaterAllowed(finalAnswer: false)
        )
        XCTAssertEqual(text(liveStatus: status, failed: false), .status(.noVideoRetryWait))
        XCTAssertEqual(text(liveStatus: status, failed: true), .status(.noVideoRetryWait))
    }

    func testVideoThatNeverDrawsBesideAPlayingTileIsADecoderLimit() {
        XCTAssertTrue(infers(sourceHasVideo: true))
        XCTAssertFalse(infers(sourceHasVideo: true, otherTileDraws: false))
        // Code review 10 C10-1: only a first open of a channel this tile never drew.
        XCTAssertFalse(infers(reconnectAwaited: true, sourceHasVideo: true))
        XCTAssertFalse(infers(drewBefore: true, sourceHasVideo: true))
    }

    func testDecoderErrorSaysTheDecoderWords() {
        XCTAssertTrue(Rules.isDecoderError(domain: "NSOSStatusErrorDomain", code: -12913))
        XCTAssertTrue(Rules.isDecoderError(domain: "AVFoundationErrorDomain", code: -11839))
        XCTAssertEqual(Rules.failureClass(httpStatus: nil, decoderError: true), "decoder")
        XCTAssertEqual(text(liveStatus: .ended, decoderError: true, failed: true), .noDecoder)
    }

    func testRefusedTileKeepsTheBusyWords() {
        XCTAssertTrue(Rules.isConnectionsBusyResponse(httpStatus: 503, responseBody: nil))
        XCTAssertEqual(Rules.failureClass(httpStatus: 503, decoderError: false), "connectionsInUse")
        XCTAssertEqual(text(liveStatus: .ended, httpStatus: 503, failed: true), .http(503))
    }
}
