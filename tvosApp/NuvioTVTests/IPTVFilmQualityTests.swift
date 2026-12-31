import XCTest
@testable import NuvioTV

/// 2.5 T9: what was seen while a provider's film copy played. All names and addresses are invented.
final class IPTVFilmQualityTests: XCTestCase {
    private var profile: FilmTestProfile!

    override func setUp() {
        super.setUp()
        profile = FilmTestProfile()
    }

    override func tearDown() {
        profile.remove()
        super.tearDown()
    }

    private let full = IPTVFilmMeasuredQuality(
        width: 3_840, height: 2_160, videoCodec: "HEVC", hdr: "Dolby Vision", audioCodec: "EAC3", audioChannels: 6
    )

    private func quality() throws -> IPTVFilmQualityStore { try XCTUnwrap(IPTVFilmQualityStore(profileID: profile.id)) }

    private func measured(
        _ width: Int = 3_840, _ height: Int = 2_160, _ codec: String? = "hevc", range: String? = "SDR", audio: String? = "eac3"
    ) -> IPTVFilmMeasuredQuality? {
        .of(width: width, height: height, videoCodec: codec, dynamicRange: range, audioCodec: audio, audioChannels: 6)
    }

    // MARK: - Store

    func testWhatIsRecordedIsReadAgain() throws {
        let height = IPTVFilmMeasuredQuality(height: 1_080)
        try quality().record(full, for: "a")
        try quality().record(height, for: "b")
        XCTAssertEqual(try quality().load(), ["a": full, "b": height])
    }

    func testTheOldestGoesAndARepeatedCopyIsTheNewest() throws {
        let store = try quality()
        // Filled at once: 2,000 single records would write the whole list each time.
        let entries = (0..<IPTVFilmQualityStore.limit).map { ["k": "\($0)", "q": ["h": $0 + 1]] as [String: Any] }
        ProfileSettings.store(for: profile.id).set(
            try JSONSerialization.data(withJSONObject: entries), forKey: LiveTVGlassStores.filmQualityKey
        )
        XCTAssertEqual(store.load().count, 2_000)
        store.record(full, for: "0")
        XCTAssertEqual(store.load().count, 2_000)
        store.record(full, for: "new")
        let all = store.load()
        XCTAssertEqual(all.count, 2_000)
        XCTAssertEqual(all["0"], full)
        XCTAssertEqual(all["new"], full)
        XCTAssertNil(all["1"])
        XCTAssertEqual(all["2"]?.height, 3)
    }

    func testAnUnreadableValueIsEmpty() throws {
        ProfileSettings.store(for: profile.id).set(Data("no list".utf8), forKey: LiveTVGlassStores.filmQualityKey)
        XCTAssertEqual(try quality().load(), [:])
        try quality().record(full, for: "a")
        XCTAssertEqual(try quality().load(), ["a": full])
    }

    func testProfilesAreSeparate() throws {
        let other = FilmTestProfile()
        defer { other.remove() }
        try quality().record(full, for: "a")
        XCTAssertEqual(IPTVFilmQualityStore(profileID: other.id)?.load(), [:])
        XCTAssertNil(IPTVFilmQualityStore(profileID: ""))
    }

    func testTwoWritersLoseNothing() throws {
        let store = try quality(), second = try quality(), full = full
        DispatchQueue.concurrentPerform(iterations: 40) { ($0 % 2 == 0 ? store : second).record(full, for: "\($0)") }
        XCTAssertEqual(store.load().count, 40)
    }

    func testARemovedProviderAndADeletedProfileLeaveNothing() throws {
        let one = UUID(), two = UUID()
        func key(_ id: UUID) -> String { IPTVFilmQualityStore.key(sourceID: id, filmID: "8", accountID: 1, copyStreamID: "11") }
        try quality().record(full, for: key(one))
        try quality().record(full, for: key(two))
        try quality().remove(sourceID: one)
        XCTAssertEqual(try quality().load(), [key(two): full])
        LiveTVGlassStores.removeAll(defaults: ProfileSettings.store(for: profile.id))
        XCTAssertEqual(try quality().load(), [:])
    }

    func testOnlyAFilmWithCopiesHasAKey() {
        let id = UUID()
        func played(_ account: Int?, _ copy: String?) -> IPTVFilmPlayedCopy {
            IPTVFilmPlayedCopy(sourceID: id, providerName: "My TV", filmID: "8", accountID: account, copyStreamID: copy)
        }
        XCTAssertEqual(IPTVFilmQualityStore.key(of: played(3, "11")), "\(id.uuidString):8:3:11")
        XCTAssertNil(IPTVFilmQualityStore.key(of: played(nil, nil)))
        XCTAssertNil(IPTVFilmQualityStore.key(of: played(3, nil)))
    }

    // MARK: - Words

    func testTheWordsOfAMeasuredCopy() throws {
        XCTAssertEqual(measured(range: "Dolby Vision P8.1"), full)
        XCTAssertEqual(IPTVFilmLine.measuredLabel(full), "4K measured · HEVC · Dolby Vision · EAC3 5.1")
        XCTAssertEqual(IPTVFilmLine.measuredLabel(try XCTUnwrap(measured())), "4K measured · HEVC · EAC3 5.1")
        // MPV's names.
        XCTAssertEqual(measured(1_920, 1_080, "H.264", range: "Dolby Vision P8 → HDR10/PQ", audio: "truehd"), IPTVFilmMeasuredQuality(
            width: 1_920, height: 1_080, videoCodec: "H.264", hdr: "Dolby Vision", audioCodec: "TrueHD", audioChannels: 6
        ))
        XCTAssertNil(measured(3_840, 2_160, "Unknown", audio: nil)?.videoCodec)
        XCTAssertNil(measured(0, 2_160))
        XCTAssertNil(measured(3_840, 0))
    }

    func testTheKindsOfHDR() {
        XCTAssertEqual(IPTVFilmLine.hdr("HDR10/PQ"), "HDR10")
        XCTAssertEqual(IPTVFilmLine.hdr("HDR10+"), "HDR10+")
        XCTAssertEqual(IPTVFilmLine.hdr("HLG"), "HLG")
        XCTAssertNil(IPTVFilmLine.hdr("SDR"))
        XCTAssertNil(IPTVFilmLine.hdr(nil))
    }

    func testTheNoticeIsForA4KLabelOnASmallerPicture() {
        XCTAssertEqual(measured(2_999, 1_080)?.mismatchNotice(category: "Films 4K"), "Dispatcharr played a different copy (1080p)")
        XCTAssertEqual(measured(720, 576)?.mismatchNotice(category: "Films UHD"), "Dispatcharr played a different copy (SD)")
        XCTAssertNil(measured(3_000, 1_600)?.mismatchNotice(category: "Films 4K"))
        XCTAssertNil(measured(1_920, 1_080)?.mismatchNotice(category: "Films"))
    }

    // MARK: - The list

    func testARecordChangesTheLineAndTheOrder() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        let copies = [
            IPTVFilmCopy(accountID: 1, streamID: "11", containerExtension: "mkv", category: "Films 4K"),
            IPTVFilmCopy(accountID: 2, streamID: "12", containerExtension: "mkv", category: "Films")
        ]
        let builder = try profile.store.makeBuilder(profileID: profile.id, sourceID: source.id)
        try builder.add(.film(IPTVFilmEntry(
            streamID: "8", tmdbID: "77", name: "Paper Lanterns", year: 2020, containerExtension: "mkv"
        )))
        try builder.add(.copies(streamID: "8", copies))
        _ = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try profile.store.install(builder, profileID: profile.id, sourceID: source.id) { true }
        let page = try XCTUnwrap(IPTVFilmPage(
            contentID: "tt0000001", type: "movie", title: "Paper Lanterns", year: 2020, tmdbID: 77, profileID: profile.id
        ))
        let details = IPTVFilmDetailsCache()
        func find() -> IPTVFilmStreams.Found {
            IPTVFilmStreams.find(
                page, store: profile.store, library: { _ in nil }, details: details,
                measured: IPTVFilmQualityStore.lookup(profileID: profile.id)
            )
        }
        func lines() -> [String?]? { find().groups.first?.streams.map(\.description) }
        XCTAssertEqual(lines(), ["4K (provider) · Films 4K · MKV", "Films · MKV"])
        // As the player finds the key: from the address of the source it plays.
        for (index, height) in [1_080, 2_160].enumerated() {
            let address = try XCTUnwrap(find().groups.first?.streams.first { $0.url?.hasSuffix("stream_id=1\(index + 1)") == true }?.url)
            let played = try XCTUnwrap(IPTVFilmPlayedCopy.of(address, profileID: profile.id))
            try quality().record(IPTVFilmMeasuredQuality(height: height), for: try XCTUnwrap(IPTVFilmQualityStore.key(of: played)))
        }
        XCTAssertEqual(lines(), ["4K measured · Films · MKV", "1080p measured · Films 4K · MKV"])
        // The details still go to the server's own copy, its first.
        XCTAssertEqual(find().questions.count, 1)
        XCTAssertEqual(find().questions.first?.streamID.hasSuffix("stream_id=11"), true)
        profile.setSwitch(false)
        XCTAssertTrue(find().groups.isEmpty)
    }
}
