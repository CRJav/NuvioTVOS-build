import SportsCore
import XCTest
@testable import NuvioTV

/// 2.6 T6: the Sports settings of a profile and what Sports remembers until the app ends.
final class SportsStoresTests: XCTestCase {
    private let keys = [
        LiveTVGlassStores.sportsFollowedTeamsKey, LiveTVGlassStores.sportsStarredSportsKey,
        LiveTVGlassStores.sportsStarredSoccerLeaguesKey, LiveTVGlassStores.sportsShowScoreSpoilersKey,
        LiveTVGlassStores.sportsChooseChannelOnClickKey, LiveTVGlassStores.sportsProviderOrderKey,
        LiveTVGlassStores.sportsHomeCityKey,
    ]
    private let replayKeys = [LiveTVGlassStores.replaysOffKey, LiveTVGlassStores.sportsReplayPlacesKey]
    private final class Counter: @unchecked Sendable { var posts = 0 }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var profile: FilmTestProfile!
    private var other: FilmTestProfile!

    override func setUp() {
        super.setUp()
        profile = FilmTestProfile()
        other = FilmTestProfile()
    }

    override func tearDown() {
        other.remove()
        profile.remove()
        super.tearDown()
    }

    private func store(_ profile: FilmTestProfile) throws -> SportsSettingsStore {
        try XCTUnwrap(SportsSettingsStore(profileID: profile.id))
    }

    private func storedKeys(_ profile: FilmTestProfile) -> [String] {
        keys.filter { ProfileSettings.store(for: profile.id).object(forKey: $0) != nil }
    }

    /// Something other than the default everywhere.
    private func fill(_ store: SportsSettingsStore) {
        store.setFollowedTeams([FollowedSportsTeam(leagueKey: "hockey/nhl", teamID: "5", name: "Team 5", logoURL: nil)])
        store.setStarredSports(["nfl", "f1"])
        store.setStarredSoccerLeagues(["soccer/eng.1"])
        store.setShowsScoreSpoilers(true)
        store.setChoosesChannelOnClick(true)
        store.setProviderOrder(["b", "a"])
        store.setHomeCity("  Rivertown\n")
    }

    func testDefaults() throws {
        XCTAssertEqual(try store(profile).load(), SportsSettings())
        let plain = SportsSettings()
        XCTAssertFalse(plain.showsScoreSpoilers)
        XCTAssertFalse(plain.choosesChannelOnClick)
        XCTAssertEqual(plain.homeCity, "")
        XCTAssertNil(SportsSettingsStore(profileID: ""))
    }

    func testEverySettingIsReadBackAndADefaultRemovesItsKey() throws {
        let store = try store(profile)
        fill(store)
        XCTAssertEqual(storedKeys(profile), keys)
        XCTAssertEqual(store.load(), SportsSettings(
            followedTeams: [FollowedSportsTeam(leagueKey: "hockey/nhl", teamID: "5", name: "Team 5", logoURL: nil)],
            starredSports: ["nfl", "f1"], starredSoccerLeagues: ["soccer/eng.1"], showsScoreSpoilers: true,
            choosesChannelOnClick: true, providerOrder: ["b", "a"], homeCity: "Rivertown"
        ))
        XCTAssertEqual(storedKeys(other), [])
        store.setFollowedTeams([])
        store.setStarredSports([])
        store.setStarredSoccerLeagues([])
        store.setShowsScoreSpoilers(false)
        store.setChoosesChannelOnClick(false)
        store.setProviderOrder([])
        store.setHomeCity("  ")
        XCTAssertEqual(storedKeys(profile), [])
        XCTAssertEqual(store.load(), SportsSettings())
    }

    func testOnlyAChangeIsPosted() throws {
        let store = try store(profile)
        let id = profile.id
        let counter = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: SportsSettingsStore.didChange, object: nil, queue: nil
        ) { if $0.object as? String == id { counter.posts += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        store.setHomeCity("")
        store.setShowsScoreSpoilers(false)
        XCTAssertEqual(counter.posts, 0)
        fill(store)
        XCTAssertEqual(counter.posts, 7)
        fill(store)
        XCTAssertEqual(counter.posts, 7)
        let memory = SportsSessionMemory()
        memory.showFinalScore(gameID: "1", profileID: id)
        memory.showFinalScore(gameID: "1", profileID: id)
        XCTAssertEqual(counter.posts, 8)
    }

    func testTheProviderOrderFitsTheProvidersThereAre() throws {
        let store = try store(profile)
        XCTAssertEqual(store.providerOrder(for: ["a", "b", "c"]), ["a", "b", "c"])
        store.setProviderOrder(["c", "gone", "a"])
        XCTAssertEqual(store.providerOrder(for: ["a", "b", "c", "new"]), ["c", "a", "b", "new"])
        XCTAssertEqual(store.providerOrder(for: []), [])
    }

    func testAProviderMovesOnePlaceAndStopsAtTheEnds() throws {
        let store = try store(profile)
        let list = ["a", "b", "c"]
        store.setProviderOrder(try XCTUnwrap(store.load().providerOrder(for: list, moving: "c", by: -1)))
        XCTAssertEqual(store.providerOrder(for: list), ["a", "c", "b"])
        XCTAssertNil(store.load().providerOrder(for: list, moving: "a", by: -1))
        XCTAssertNil(store.load().providerOrder(for: list, moving: "b", by: 1))
        XCTAssertNil(store.load().providerOrder(for: list, moving: "gone", by: 1))
        // "a" was removed and "new" was added: the next move stores only those there are, the new one last.
        store.setProviderOrder(try XCTUnwrap(store.load().providerOrder(for: ["new", "b", "c"], moving: "b", by: -1)))
        XCTAssertEqual(store.load().providerOrder, ["b", "c", "new"])
    }

    func testAChosenChannelAndAFailedOne() {
        let memory = SportsSessionMemory()
        memory.chooseChannel("a", gameID: "1", profileID: "p")
        XCTAssertEqual(memory.chosenChannel(gameID: "1", profileID: "p"), "a")
        XCTAssertNil(memory.chosenChannel(gameID: "1", profileID: "q"))
        // Another channel's failure leaves the choice.
        memory.markFailed("b", gameID: "1", profileID: "p", now: now)
        XCTAssertEqual(memory.chosenChannel(gameID: "1", profileID: "p"), "a")
        memory.markFailed("a", gameID: "1", profileID: "p", now: now)
        XCTAssertNil(memory.chosenChannel(gameID: "1", profileID: "p"))
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: "p", now: now), ["a", "b"])
        memory.chooseChannel("a", gameID: "1", profileID: "p")
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: "p", now: now), ["b"])
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: "p", now: now + 30 * 60), [])
        memory.clearFailedChannels(gameID: "1", profileID: "p")
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: "p", now: now), [])
    }

    func testADeletedProfileLeavesNothingAndTheOtherKeepsItsOwn() throws {
        let memory = SportsSessionMemory.shared
        for profile in [profile!, other!] {
            fill(try store(profile))
            memory.chooseChannel("a", gameID: "1", profileID: profile.id)
            memory.markFailed("b", gameID: "1", profileID: profile.id, now: now)
            memory.showFinalScore(gameID: "1", profileID: profile.id)
        }
        defer { memory.removeProfile(other.id) }
        IPTVSourceStore.removeProfile(profile.id)
        XCTAssertEqual(storedKeys(profile), [])
        XCTAssertNil(memory.chosenChannel(gameID: "1", profileID: profile.id))
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: profile.id, now: now), [])
        XCTAssertEqual(memory.shownGameIDs(profileID: profile.id), [])
        XCTAssertEqual(storedKeys(other), keys)
        XCTAssertEqual(memory.chosenChannel(gameID: "1", profileID: other.id), "a")
        XCTAssertEqual(memory.failedChannels(gameID: "1", profileID: other.id, now: now), ["b"])
        XCTAssertEqual(memory.shownGameIDs(profileID: other.id), ["1"])
    }

    // MARK: - Replays (2.6 T13)

    private func places(_ profile: FilmTestProfile) throws -> SportsReplayPlaces {
        try XCTUnwrap(SportsReplayPlaces(profileID: profile.id))
    }

    func testReplaysAreOnUntilTurnedOffForThatProfile() throws {
        let one = UUID(), two = UUID()
        let mine = try XCTUnwrap(LiveTVGlassReplaysStore(profileID: profile.id))
        let theirs = try XCTUnwrap(LiveTVGlassReplaysStore(profileID: other.id))
        mine.set(false, sourceID: one)
        XCTAssertEqual([mine.isOn(sourceID: one), mine.isOn(sourceID: two), theirs.isOn(sourceID: one)], [false, true, true])
        mine.set(true, sourceID: one)
        XCTAssertTrue(mine.isOn(sourceID: one))
        XCTAssertNil(mine.defaults.object(forKey: LiveTVGlassStores.replaysOffKey), "on is stored as nothing")
    }

    func testAPlaceIsKeptPerProfileAndGoesWithIt() throws {
        for profile in [profile!, other!] {
            try XCTUnwrap(LiveTVGlassReplaysStore(profileID: profile.id)).set(false, sourceID: UUID())
        }
        try places(profile).note("a", position: 100, duration: 1000, now: now)
        XCTAssertNil(try places(other).place(for: "a"))
        try places(other).note("a", position: 200, duration: 1000, now: now)
        XCTAssertEqual(try places(profile).place(for: "a"), SportsReplayPlace(position: 100, duration: 1000, date: now))
        IPTVSourceStore.removeProfile(profile.id)
        for key in replayKeys {
            XCTAssertNil(ProfileSettings.store(for: profile.id).object(forKey: key))
            XCTAssertNotNil(ProfileSettings.store(for: other.id).object(forKey: key))
        }
        XCTAssertNil(SportsReplayPlaces(profileID: ""))
    }

    func testAFinishedReplayLosesItsPlaceAndItsStartAndOddValuesChangeNothing() throws {
        let places = try places(profile)
        places.note("a", position: 9.9, duration: 1000, now: now)
        XCTAssertNil(places.place(for: "a"))
        places.note("a", position: 10, duration: 1000, now: now)
        XCTAssertEqual(places.place(for: "a")?.position, 10)
        for (position, duration) in [
            (5.0, 1000.0), (.nan, 1000), (.infinity, 1000), (0, 1000), (-1, 1000), (500, 0), (500, .infinity), (500, .nan), (500, -1),
        ] {
            places.note("a", position: position, duration: duration, now: now + 1)
            XCTAssertEqual(places.place(for: "a"), SportsReplayPlace(position: 10, duration: 1000, date: now))
        }
        places.note("a", position: 899, duration: 1000, now: now)
        XCTAssertEqual(places.place(for: "a")?.position, 899)
        places.note("a", position: 900, duration: 1000, now: now)
        XCTAssertNil(places.place(for: "a"))
        XCTAssertNil(places.defaults.object(forKey: LiveTVGlassStores.sportsReplayPlacesKey))
    }

    func testTheNewestFiftyPlacesAreKept() throws {
        let places = try places(profile)
        for index in 0..<50 { places.note("\(index)", position: 100, duration: 1000, now: now + Double(index)) }
        places.note("0", position: 200, duration: 1000, now: now + 50)
        places.note("new", position: 100, duration: 1000, now: now + 51)
        XCTAssertNil(places.place(for: "1"))
        XCTAssertEqual(places.place(for: "0")?.position, 200)
        XCTAssertEqual((2..<50).filter { places.place(for: "\($0)") != nil }.count, 48)
        XCTAssertNotNil(places.place(for: "new"))
    }
}
