@testable import AetherEngine
import XCTest
@testable import NuvioTV

/// 2.5 T9: a provider's film in the player: no MPV after a refusal, no second connection. All addresses are invented.
@MainActor
final class IPTVFilmPlayerFallbackTests: XCTestCase {
    private var profile: FilmTestProfile!
    private var previousProfileID: String?
    private var previousIsPrimary = false
    private let film = URL(string: "http://one.example.com:8080/movie/user/pass/42.mkv?m3u_account_id=1&stream_id=11")!

    override func setUp() async throws {
        previousProfileID = ProfileSettings.activeProfileID
        previousIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        profile = FilmTestProfile()
        try profile.save([FilmTestProfile.xtream("My TV")])
        ProfileSettings.setActiveProfile(profile.id, isPrimary: false)
    }

    override func tearDown() async throws {
        ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousIsPrimary)
        profile.remove()
    }

    /// The player and the error left after `info` ended the load of `url`.
    private func outcome(_ info: PlaybackErrorInfo, url: URL) throws -> (backend: PlayerBackendKind, error: String?, info: PlaybackErrorInfo?) {
        let aether = try XCTUnwrap(AetherPlaybackController())
        let coordinator = PlaybackSessionCoordinator(
            aetherController: aether, aetherControllerFactory: { aether }, engineSettingProvider: { "Auto" }, loadDispatcher: { _, _, _ in }
        )
        defer { coordinator.stopAll() }
        coordinator.load(PlaybackLoadRequest(videoURL: url))
        XCTAssertEqual(coordinator.activeBackend, .aether)
        aether.engine.errorInfo = info
        aether.onTerminalError?("failed")
        return (coordinator.activeBackend, coordinator.lastLoadError, coordinator.aetherController?.engine.errorInfo)
    }

    private let refusal = PlaybackErrorInfo(kind: .sourceRateLimited, message: "", underlyingDomain: nil, underlyingCode: 503)

    func testARefusedFilmDoesNotGoToMPV() throws {
        let result = try outcome(refusal, url: film)
        XCTAssertEqual(result.backend, .aether)
        XCTAssertEqual(result.error, "failed")
        XCTAssertEqual(result.info?.underlyingCode, 503)
    }

    func testADecodeErrorGoesToMPV() throws {
        let decode = PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "", underlyingDomain: nil, underlyingCode: nil)
        let result = try outcome(decode, url: film)
        XCTAssertEqual(result.backend, .mpv)
        XCTAssertNil(result.error)
    }

    func testOtherStreamsAndTheSwitchOffGoToMPV() throws {
        XCTAssertEqual(try outcome(refusal, url: URL(string: "https://two.example.com/movie/a/b/42.mkv")!).backend, .mpv)
        profile.setSwitch(false)
        XCTAssertEqual(try outcome(refusal, url: film).backend, .mpv)
    }

    func testTheDiskCacheIsNotForAProvidersFilm() {
        let request = PlaybackLoadRequest(videoURL: film)
        XCTAssertFalse(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: request))
        profile.setSwitch(false)
        XCTAssertTrue(PlaybackSessionCoordinator.shouldUseHybridDiskCache(isEnabled: true, request: request))
    }
}
