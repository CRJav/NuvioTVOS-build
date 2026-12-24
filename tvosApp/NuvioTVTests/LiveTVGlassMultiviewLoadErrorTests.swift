import AetherEngine
import XCTest
@testable import NuvioTV

/// Device check 4 fault 9 (fixed in 3ba77426) and fault 7 (same commit): a Multiview tile the server refuses says why,
/// and the engine's slot wait can be turned off for it.
final class LiveTVGlassMultiviewLoadErrorTests: XCTestCase {
    private typealias TileFailure = LiveTVGlassMultiviewController.TileFailure

    /// The status `LiveTVGlassMultiviewController.fail` reads from a failure.
    private func httpStatus(_ failure: TileFailure) -> Int? {
        failure.kind.flatMap {
            LiveTVGlassOpenFailureKind.httpStatus(
                kind: PlaybackErrorKind(rawValue: $0), underlyingCode: failure.underlyingCode
            )
        }
    }

    private func words(status: Int?) -> String? {
        LiveTVGlassMultiviewTileText.choose(
            urlMissing: false, liveStatus: .ended, drewPicture: false, slowRetry: false,
            httpStatus: status, decoderError: false, failed: true
        )?.words(providerName: "My TV")
    }

    /// Fails with the mapping before 3ba77426, which dropped the engine's error (kind and code nil).
    func testRateLimited503LoadErrorSaysConnectionsInUse() {
        let info = PlaybackErrorInfo(kind: .sourceRateLimited, message: "refused", underlyingCode: 503)
        let failure = TileFailure.ofLoadError(info)

        XCTAssertTrue(failure.loadThrew)
        XCTAssertEqual(failure.kind, PlaybackErrorKind.sourceRateLimited.rawValue)
        let status = httpStatus(failure)
        XCTAssertEqual(status, 503)
        XCTAssertEqual(LiveTVGlassDispatcharrError.classify(httpStatusCode: status, responseBody: nil), .connectionsInUse)
        XCTAssertTrue(LiveTVGlassMultiviewFailureRules.isConnectionsBusyResponse(httpStatus: status, responseBody: nil))
        XCTAssertEqual(
            LiveTVGlassMultiviewFailureRules.failureClass(httpStatus: status, decoderError: false), "connectionsInUse"
        )
        XCTAssertEqual(words(status: status), LiveTVGlassLiveErrorWords.httpErrorMessage(status: 503, providerName: "My TV"))
        XCTAssertNotEqual(words(status: status), words(status: nil))
    }

    func testUntypedLoadErrorDoesNotSayConnectionsInUse() {
        let failure = TileFailure.ofLoadError(nil)

        XCTAssertEqual(
            failure, TileFailure(kind: nil, underlyingDomain: nil, underlyingCode: nil, loadThrew: true)
        )
        let status = httpStatus(failure)
        XCTAssertNil(status)
        XCTAssertFalse(LiveTVGlassMultiviewFailureRules.isConnectionsBusyResponse(httpStatus: status, responseBody: nil))
        XCTAssertEqual(
            LiveTVGlassMultiviewFailureRules.failureClass(httpStatus: status, decoderError: false), "unreachable"
        )
        XCTAssertNotEqual(words(status: status), LiveTVGlassLiveErrorWords.httpErrorMessage(status: 503, providerName: "My TV"))
    }

    /// Does not compile before 3ba77426 (no `pumpSlotWait`; every pump waited 10 s).
    func testPumpSlotWaitDefaultsToTenSecondsAndAcceptsZero() {
        XCTAssertEqual(SourceOpenPolicy().pumpSlotWait, 10)
        XCTAssertEqual(SourceOpenPolicy(pumpSlotWait: 0).pumpSlotWait, 0)
    }
}
