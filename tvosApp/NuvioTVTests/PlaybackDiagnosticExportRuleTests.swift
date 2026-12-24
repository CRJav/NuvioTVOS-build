import XCTest
@testable import NuvioTV

/// Device check 4 fault 11 (fixed in 78926967): after an app end, a fresh process has only the kept Live TV trace.
final class PlaybackDiagnosticExportRuleTests: XCTestCase {
    private func enabled(
        sessions: Bool = false, playback: Bool = false, httpErrors: Int = 0, logs: Int = 0, liveTrace: Int = 0
    ) -> Bool {
        PlaybackDiagnosticExportRule.hasExportable(
            hasTimelineSessions: sessions, hasPlaybackSnapshot: playback,
            httpErrorCount: httpErrors, logCount: logs, liveTraceCount: liveTrace
        )
    }

    /// Fails with the rule before 78926967, which did not count the trace.
    func testKeptTraceAloneEnablesExport() {
        XCTAssertTrue(enabled(liveTrace: 1))
    }

    func testNothingToExportKeepsExportOff() {
        XCTAssertFalse(enabled())
    }

    func testEachOlderSourceStillEnablesExport() {
        XCTAssertTrue(enabled(sessions: true))
        XCTAssertTrue(enabled(playback: true))
        XCTAssertTrue(enabled(httpErrors: 1))
        XCTAssertTrue(enabled(logs: 1))
    }
}
