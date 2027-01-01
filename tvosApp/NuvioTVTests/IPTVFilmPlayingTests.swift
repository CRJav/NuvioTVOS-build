import AetherEngine
import XCTest
@testable import NuvioTV

/// 2.5 T9: a film copy of a Live TV provider while it plays. All names and addresses are invented.
final class IPTVFilmPlayingTests: XCTestCase {
    private let one = UUID(), two = UUID()

    private func credentials(_ server: String = "http://192.168.1.100:9191", _ user: String = "user", _ password: String = "pass") -> IPTVXtreamCredentials {
        IPTVXtreamCredentials(server: URL(string: server)!, username: user, password: password)
    }

    private var providers: [(id: UUID, name: String, credentials: IPTVXtreamCredentials)] {
        [(one, "My TV", credentials()), (two, "Other TV", credentials("http://192.0.2.11/base", "a b", "p@ss"))]
    }

    private func address(_ credentials: IPTVXtreamCredentials, _ id: String = "42", _ ext: String = "mkv") throws -> String {
        try XCTUnwrap(IPTVXtreamClient.vodURL(credentials: credentials, streamID: id, containerExtension: ext)).absoluteString
    }

    // MARK: - The address

    func testAFilmIsRecognisedWithAndWithoutACopy() throws {
        let film = try address(credentials())
        XCTAssertEqual(IPTVFilmPlayedCopy.match(film, in: providers), IPTVFilmPlayedCopy(
            sourceID: one, providerName: "My TV", filmID: "42", accountID: nil, copyStreamID: nil
        ))
        XCTAssertEqual(
            IPTVFilmPlayedCopy.match(IPTVFilmCopies.address(film, accountID: 3, streamID: "a/b 7"), in: providers),
            IPTVFilmPlayedCopy(sourceID: one, providerName: "My TV", filmID: "42", accountID: 3, copyStreamID: "a/b 7")
        )
    }

    func testAServerWithAPathAndALoginWithSignsAreRecognised() throws {
        let film = try address(providers[1].credentials, "7", "mp4")
        XCTAssertEqual(IPTVFilmPlayedCopy.match(film, in: providers)?.sourceID, two)
    }

    func testOtherAddressesAreNot() throws {
        XCTAssertNil(IPTVFilmPlayedCopy.match(try address(credentials("http://192.0.2.12:9191")), in: providers))
        XCTAssertNil(IPTVFilmPlayedCopy.match(try address(credentials("http://192.168.1.100:9192")), in: providers))
        XCTAssertNil(IPTVFilmPlayedCopy.match(try address(credentials("http://192.168.1.100:9191", "user", "else")), in: providers))
        let series = try XCTUnwrap(IPTVXtreamClient.seriesEpisodeURL(credentials: credentials(), episodeID: "42", containerExtension: "mkv"))
        XCTAssertNil(IPTVFilmPlayedCopy.match(series.absoluteString, in: providers))
        XCTAssertNil(IPTVFilmPlayedCopy.match("http://192.168.1.100:9191/movie/user/pass/", in: providers))
        XCTAssertNil(IPTVFilmPlayedCopy.match("", in: providers))
    }

    func testTheSwitchDecides() throws {
        let profile = FilmTestProfile()
        defer { profile.remove() }
        let source = FilmTestProfile.xtream("My TV")
        try profile.save([source])
        let film = try address(credentials("http://one.example.com:8080"))
        XCTAssertEqual(IPTVFilmPlayedCopy.of(film, profileID: profile.id)?.sourceID, source.id)
        profile.setSwitch(false)
        XCTAssertNil(IPTVFilmPlayedCopy.of(film, profileID: profile.id))
        XCTAssertNil(IPTVFilmPlayedCopy.of(film, profileID: nil))
    }

    // MARK: - The sentences

    private func words(_ kind: PlaybackErrorKind, _ code: Int? = nil, domain: String? = nil, message: String = "") -> String? {
        IPTVFilmErrorWords.message(
            info: PlaybackErrorInfo(kind: kind, message: message, underlyingDomain: domain, underlyingCode: code), providerName: "My TV"
        )
    }

    func testEveryStatusHasItsSentence() {
        let inUse = "All connections for My TV are in use. Stop another stream and try again."
        let rejected = "My TV rejected this login. Check the username and password in Settings."
        XCTAssertEqual(words(.sourceRateLimited, 503), inUse)
        XCTAssertEqual(words(.sourceRefused, 401), rejected)
        XCTAssertEqual(words(.sourceRefused, 403), rejected)
        XCTAssertEqual(words(.sourceRefused, 404), "My TV has no copy at this id. Try reloading the playlist.")
        XCTAssertEqual(words(.sourceRateLimited, 429), "You are already watching the maximum number of streams for this login.")
        XCTAssertEqual(words(.sourceRefused, 500), "My TV returned an error (HTTP 500). Try again in a moment.")
    }

    func testUnreachableOnlyWhenNothingAnswered() {
        let unreachable = "Could not reach My TV. Check the network connection and try again."
        XCTAssertEqual(words(.sourceOpenFailed, -1004, domain: NSURLErrorDomain), unreachable)
        XCTAssertEqual(words(.sourceOpenFailed, 1, domain: "Reader", message: "Failed to load: No response from server"), unreachable)
        XCTAssertEqual(words(.sourceOpenFailed, 2, domain: "Reader", message: "Failed to load: Request timed out"), unreachable)
        XCTAssertNil(words(.sourceOpenFailed, message: "Failed to load: Invalid data found when processing input"))
        XCTAssertNil(words(.softwarePipelineFailed, message: "Request timed out"))
        XCTAssertNil(IPTVFilmErrorWords.message(info: nil, providerName: "My TV"))
    }

    func testTheScreenKeepsOtherSourcesAndIsNotLive() {
        let screen = IPTVFilmErrorWords.diagnostic("Sentence", httpStatus: 503)
        XCTAssertEqual(screen.title, "Sentence")
        XCTAssertEqual(screen.httpStatusCode, 503)
        XCTAssertTrue(screen.isHostingIssue)
        XCTAssertFalse(screen.badgeText.contains("LIVE"))
    }

    // MARK: - The start

    @MainActor
    func testANoteCountsForItsOwnAddressOnce() {
        let start = IPTVFilmStart()
        start.note("a", as: .picked)
        start.started("a")
        XCTAssertEqual(start.kind(of: "a"), .picked)
        XCTAssertEqual(start.kind(of: "b"), .automatic)
        start.started("a")
        XCTAssertEqual(start.kind(of: "a"), .automatic)
    }

    @MainActor
    func testAnotherStartClearsTheNote() {
        let start = IPTVFilmStart()
        start.note("a", as: .picked)
        start.started("b")
        start.started("a")
        XCTAssertEqual(start.kind(of: "a"), .automatic)
        start.note("c", as: .library)
        start.started("c")
        XCTAssertEqual(start.kind(of: "c"), .library)
    }

    func testWhatStopsAtAFailure() {
        XCTAssertTrue(IPTVFilmStart.stopsAtFailure(kind: .picked, isProviderCopy: true))
        XCTAssertFalse(IPTVFilmStart.stopsAtFailure(kind: .picked, isProviderCopy: false))
        XCTAssertFalse(IPTVFilmStart.stopsAtFailure(kind: .automatic, isProviderCopy: true))
        XCTAssertFalse(IPTVFilmStart.stopsAtFailure(kind: .automatic, isProviderCopy: false))
        XCTAssertTrue(IPTVFilmStart.stopsAtFailure(kind: .library, isProviderCopy: true))
        XCTAssertTrue(IPTVFilmStart.stopsAtFailure(kind: .library, isProviderCopy: false))
        XCTAssertTrue(IPTVFilmStart.stopsAtFailure(kind: .game, isProviderCopy: true))
        XCTAssertTrue(IPTVFilmStart.stopsAtFailure(kind: .game, isProviderCopy: false))
    }

    // MARK: - One connection

    func testTheFilmWaitsForOurLiveStreamToClose() {
        func waits(_ lastStop: TimeInterval?, pending: Int = 0) -> Bool {
            IPTVFilmStart.waitsForLiveClose(lastStop: lastStop, now: 100, pending: pending)
        }
        XCTAssertFalse(waits(nil))
        XCTAssertTrue(waits(99.9))
        XCTAssertFalse(waits(99))
        XCTAssertTrue(waits(98.5, pending: 1))
        XCTAssertFalse(waits(98, pending: 1))
        XCTAssertFalse(waits(10))
    }

    /// With one request at a time the engine skips its tail prefetch, also when "Fast VOD Start" asks for one.
    func testOneConnectionAndOneRequestWithFastStartOffAndOn() {
        XCTAssertTrue(AetherPlaybackController.usesHeldSourceConnection(isLocalPlaybackCache: false, isRemote: true, isUsenetStream: false))
        XCTAssertEqual(
            AetherPlaybackController.maxConcurrentSourceRequests(isRemote: true, isUsenetStream: false, isTorrentStream: false), 1
        )
        XCTAssertNil(AetherPlaybackController.maxConcurrentSourceRequests(isRemote: false, isUsenetStream: false, isTorrentStream: false))
        let off = AetherPlaybackController.resolvedFastVODStartOptions(enabled: false, isLive: false, sequentialOrigin: false)
        XCTAssertNil(off.sourceTailPrefetchBytes)
        let on = AetherPlaybackController.resolvedFastVODStartOptions(enabled: true, isLive: false, sequentialOrigin: false)
        XCTAssertNotNil(on.sourceTailPrefetchBytes)
    }

    func testAProviderFilmIsNotPrewarmed() {
        func prewarms(_ isProviderFilmCopy: Bool) -> Bool {
            DetailsPlaybackPrewarmPolicy.shouldPrewarm(
                url: URL(string: "http://192.168.1.100:9191/movie/user/pass/42.mkv"), backend: .aether,
                backgroundStreamPreFetchEnabled: true, smartStreamSelectionEnabled: true, usesExternalPlayer: false,
                isPlayableMovieOrEpisode: true, isLiveOrSports: false, isProviderFilmCopy: isProviderFilmCopy
            )
        }
        XCTAssertTrue(prewarms(false))
        XCTAssertFalse(prewarms(true))
    }
}
