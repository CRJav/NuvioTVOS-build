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
}
