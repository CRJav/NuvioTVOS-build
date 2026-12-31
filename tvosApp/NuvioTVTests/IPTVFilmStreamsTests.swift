import XCTest
@testable import NuvioTV

/// 2.5 T8: the providers' films as sources of a film's page. All names are invented.
final class IPTVFilmStreamsTests: XCTestCase {
    private var profile: FilmTestProfile!
    private var details: IPTVFilmDetailsCache!

    override func setUp() {
        super.setUp()
        profile = FilmTestProfile()
        details = IPTVFilmDetailsCache()
    }

    override func tearDown() {
        profile.remove()
        super.tearDown()
    }

    private let full = IPTVFilmDetails(
        height: 1_080, videoCodec: "hevc", audioCodec: "eac3", audioChannels: "6", durationSeconds: 5_400, bitrateKbps: 8_500
    )

    private func film(_ id: String, _ name: String = "EN - Paper Lanterns (2020)", tmdb: String? = "77", year: Int = 2020) -> IPTVFilmEntry {
        IPTVFilmEntry(streamID: id, tmdbID: tmdb, name: name, year: year, containerExtension: "mkv")
    }

    private func copy(_ account: Int, _ id: String, _ category: String, _ ext: String = "mkv") -> IPTVFilmCopy {
        IPTVFilmCopy(accountID: account, streamID: id, containerExtension: ext, category: category)
    }

    private func install(_ films: [IPTVFilmEntry], copies: [String: [IPTVFilmCopy]] = [:], _ source: IPTVSource) throws {
        let builder = try profile.store.makeBuilder(profileID: profile.id, sourceID: source.id)
        for film in films { try builder.add(.film(film)) }
        for (id, copies) in copies { try builder.add(.copies(streamID: id, copies)) }
        _ = try builder.finish(state: IPTVFilmStoreState(lastSuccessMs: 1, origin: "a"))
        _ = try profile.store.install(builder, profileID: profile.id, sourceID: source.id) { true }
    }

    private func page(
        _ id: String = "tt0000001", type: String = "movie", title: String? = "Paper Lanterns", year: Int? = 2020, tmdb: Int? = 77
    ) -> IPTVFilmPage? {
        IPTVFilmPage(contentID: id, type: type, title: title, year: year, tmdbID: tmdb, profileID: profile.id)
    }

    private func find(
        _ page: IPTVFilmPage?, library: (String) -> IPTVVODItem? = { _ in nil },
        measured: (IPTVFilmCandidate, IPTVFilmCopy) -> IPTVFilmMeasuredQuality? = { _, _ in nil }
    ) throws -> IPTVFilmStreams.Found {
        IPTVFilmStreams.find(try XCTUnwrap(page), store: profile.store, library: library, details: details, measured: measured)
    }

    // MARK: - Lines

    func testTheLineOfAFilmWithoutCopies() {
        XCTAssertEqual(IPTVFilmLine.quality(containerExtension: "mkv", details: full), "MKV · 1080p · HEVC · EAC3 5.1 · 1h 30m · 8.5 Mbps")
        XCTAssertEqual(IPTVFilmLine.quality(containerExtension: "mp4", details: nil), "MP4")
        XCTAssertEqual(IPTVFilmLine.quality(containerExtension: "mp4", details: IPTVFilmDetails()), "MP4")
        XCTAssertEqual(IPTVFilmLine.quality(containerExtension: "mp4", details: IPTVFilmDetails(audioChannels: "2")), "MP4 · 2.0")
    }

    func testTheLineOfACopy() {
        let uhd = copy(1, "5", "Films UHD"), plain = copy(1, "5", "Films", "mp4")
        XCTAssertEqual(IPTVFilmLine.copy(uhd, details: nil, measured: nil), "4K (provider) · Films UHD · MKV")
        XCTAssertEqual(IPTVFilmLine.copy(plain, details: nil, measured: nil), "Films · MP4")
        XCTAssertEqual(IPTVFilmLine.copy(copy(1, "5", " "), details: nil, measured: nil), "MKV")
        XCTAssertEqual(
            IPTVFilmLine.copy(plain, details: full, measured: nil), "Films · MP4 · 1080p · HEVC · EAC3 5.1 · 1h 30m · 8.5 Mbps"
        )
        let measured = IPTVFilmMeasuredQuality(height: 1_080, videoCodec: "HEVC", hdr: "HDR10", audioCodec: "E-AC-3", audioChannels: 6)
        XCTAssertEqual(IPTVFilmLine.copy(uhd, details: nil, measured: measured), "1080p measured · HEVC · HDR10 · E-AC-3 5.1 · Films UHD · MKV")
        XCTAssertEqual(IPTVFilmLine.copy(uhd, details: nil, measured: IPTVFilmMeasuredQuality()), "Films UHD · MKV")
    }

    func testTheParts() {
        XCTAssertEqual([nil, 0, 480, 699, 700, 999, 1_000, 1_999, 2_000].map { IPTVFilmLine.resolution($0) },
                       [nil, nil, "SD", "SD", "720p", "720p", "1080p", "1080p", "4K"])
        XCTAssertEqual(["h265", " HEVC ", "avc1", "h264", "av1", "vp9", "mpeg2", " ", nil].map { IPTVFilmLine.videoCodec($0) },
                       ["HEVC", "HEVC", "H.264", "H.264", "AV1", "VP9", "MPEG2", nil, nil])
        XCTAssertEqual(["truehd", "eac3", "AC3", "dts-hd", "aac", "flac", "opus", "mp3", "vorbis", ""].map { IPTVFilmLine.audioCodec($0) },
                       ["TrueHD", "EAC3", "AC3", "DTS", "AAC", "FLAC", "Opus", "MP3", "VORBIS", nil])
        XCTAssertEqual(["1", "2", "6", "7", "8", "4", "0", "-1", "stereo", nil].map { IPTVFilmLine.channels($0) },
                       ["1.0", "2.0", "5.1", "6.1", "7.1", "4ch", nil, nil, nil, nil])
        XCTAssertEqual([nil, 0, 59, 60, 2_700, 3_600, 5_400].map { IPTVFilmLine.runtime($0) },
                       [nil, nil, nil, "1m", "45m", "1h", "1h 30m"])
        XCTAssertEqual([nil, 0, 999, 1_000, 1_250, 1_949, 9_950, 24_300].map { IPTVFilmLine.bitrate($0) },
                       [nil, nil, "999 Kbps", "1.0 Mbps", "1.3 Mbps", "1.9 Mbps", "10.0 Mbps", "24.3 Mbps"])
    }

    // MARK: - Details

    private func parsed(_ json: String) throws -> IPTVFilmDetails { try IPTVFilmDetails.parse(Data(json.utf8)) }

    func testDetailsAreReadFromStringsAndNumbers() throws {
        XCTAssertEqual(try parsed("""
            {"info":{"video":{"height":1080,"codec_name":"hevc"},"audio":{"codec_name":"eac3","channels":6},
            "duration_secs":5400,"bitrate":8500},"movie_data":{"container_extension":"mkv"}}
            """), full)
        XCTAssertEqual(try parsed("""
            {"info":{"video":{"height":"1080","codec_name":"hevc"},"audio":{"codec_name":"eac3","channels":"6"},
            "duration":"01:30:00","bitrate":"8500"}}
            """), full)
    }

    func testMissingPartsLeaveTheirFieldsEmpty() throws {
        XCTAssertEqual(try parsed(#"{"info":{"video":[],"audio":[],"bitrate":null,"duration_secs":60}}"#), IPTVFilmDetails(durationSeconds: 60))
        XCTAssertEqual(try parsed(#"{"info":[]}"#), IPTVFilmDetails())
        XCTAssertEqual(try parsed("{}"), IPTVFilmDetails())
        XCTAssertThrowsError(try parsed("[]"))
        XCTAssertThrowsError(try parsed("<html>"))
        let durations = ["90", "02:30", "1:x", "-1:00", "", "1:2:3:4", "9999999999999999:00:00"]
        XCTAssertEqual(try durations.map { try parsed(#"{"info":{"duration":"\#($0)"}}"#).durationSeconds }, [90, 150, nil, nil, nil, nil, nil])
    }

    // MARK: - The page

    func testOnlyAFilmHasAPage() {
        XCTAssertNil(page(type: "series"))
        XCTAssertNil(page(title: nil, tmdb: nil))
        XCTAssertNil(page(title: " ", tmdb: 0))
        XCTAssertNil(IPTVFilmPage(contentID: "tt1", type: "movie", title: "A", year: 1, tmdbID: 1, profileID: nil))
        XCTAssertEqual(page("tmdb:603", title: nil, tmdb: nil)?.tmdbID, 603)
        XCTAssertEqual(page("tmdb:603", tmdb: 77)?.tmdbID, 77)
        let id = UUID()
        XCTAssertNil(page(IPTVVODItem.makeContentID(sourceID: id, kind: .series, providerID: "9")))
        XCTAssertEqual(
            page(IPTVVODItem.makeContentID(sourceID: id, kind: .movie, providerID: "9"), title: nil, tmdb: nil)?.ownFilm,
            IPTVFilmPage.OwnFilm(sourceID: id, streamID: "9")
        )
    }

    // MARK: - Groups

    func testEachProviderHasAGroupInTheViewersOrder() throws {
        let two = FilmTestProfile.xtream("Two", server: "http://two.example.com"), one = FilmTestProfile.xtream()
        try profile.save([two, one])
        try install([film("8")], one)
        try install([film("9", "Paper Lanterns", tmdb: nil)], two)
        let found = try find(page())
        XCTAssertEqual(found.groups.map(\.displayName), ["IPTV · Two", "IPTV · One"])
        XCTAssertEqual(found.groups.map(\.addonId), [two, one].map { StreamSourceOrder.providerGroupID($0.id) })
        XCTAssertEqual(found.groups.map(\.isLoading), [false, false])
        let stream = try XCTUnwrap(found.groups.last?.streams.first)
        XCTAssertEqual(stream.url, "http://one.example.com:8080/movie/user/pass/8.mkv")
        XCTAssertEqual(stream.name, IPTVFilmTitle.cleanedForDisplay("EN - Paper Lanterns (2020)"))
        XCTAssertEqual(stream.description, "MKV")
        XCTAssertEqual(stream.addonName, "IPTV · One")
        XCTAssertEqual(stream.filename, "EN - Paper Lanterns (2020).mkv")
        XCTAssertEqual(found.questions.map(\.streamID), found.groups.map { $0.streams[0].id })
    }

    func testNoMatchGivesNoGroup() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], source)
        XCTAssertTrue(try find(page(title: "Paper Harbour", tmdb: 78)).groups.isEmpty)
        XCTAssertTrue(try find(page(year: nil, tmdb: nil)).groups.isEmpty)
        XCTAssertEqual(try find(page(title: nil, year: nil)).groups.count, 1)
    }

    func testProvidersThatAreOffGiveNothing() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], source)
        let own = page(IPTVVODItem.makeContentID(sourceID: source.id, kind: .movie, providerID: "8"))
        XCTAssertEqual(try find(own).groups.count, 1)
        let useVod = try XCTUnwrap(LiveTVGlassUseVodStore(profileID: profile.id))
        useVod.set(false, sourceID: source.id)
        XCTAssertTrue(try find(page()).groups.isEmpty)
        XCTAssertTrue(try find(own).groups.isEmpty)
        useVod.set(true, sourceID: source.id)
        profile.setSwitch(false)
        XCTAssertTrue(try find(page()).groups.isEmpty)
        profile.setSwitch(true)
        var off = source
        off.isEnabled = false
        try profile.save([off])
        XCTAssertTrue(try find(page()).groups.isEmpty)
    }

    func testAPageOfTheProvidersOwnListShowsOnlyThatFilm() throws {
        let one = FilmTestProfile.xtream(), two = FilmTestProfile.xtream("Two", server: "http://two.example.com")
        try profile.save([one, two])
        for source in [one, two] { try install([film("8"), film("9")], source) }
        let found = try find(page(IPTVVODItem.makeContentID(sourceID: two.id, kind: .movie, providerID: "9")))
        XCTAssertEqual(found.groups.flatMap(\.streams).map(\.url), ["http://two.example.com/movie/user/pass/9.mkv"])
    }

    func testAPageFromHomeWorksWithoutAFilmList() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        let id = IPTVVODItem.makeContentID(sourceID: source.id, kind: .movie, providerID: "9")
        let item = IPTVVODItem(
            id: id, sourceID: source.id, sourceName: "One", sourceKind: .xtream, kind: .movie, providerID: "9", name: "Paper Kites",
            normalizedTitle: "paper kites", year: nil, tmdbID: nil, posterURL: nil, backdropURL: nil, category: nil, rating: nil,
            plot: nil, containerExtension: "avi", streamURL: nil, stalkerCommand: nil
        )
        let stream = try XCTUnwrap(find(page(id), library: { $0 == id ? item : nil }).groups.first?.streams.first)
        XCTAssertEqual(stream.url, "http://one.example.com:8080/movie/user/pass/9.avi")
        XCTAssertEqual(stream.name, "Paper Kites")
        XCTAssertTrue(try find(page(id)).groups.isEmpty)
    }

    // MARK: - Copies

    /// The server's own copy is its first one, wherever the order puts it.
    func testOnlyTheServersOwnCopyGetsTheDetails() async throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], copies: ["8": [copy(1, "11", "Films"), copy(2, "12", "Films 4K"), copy(2, "13", "Films")]], source)
        let found = try find(page())
        let streams = try XCTUnwrap(found.groups.first).streams
        let base = "http://one.example.com:8080/movie/user/pass/8.mkv?m3u_account_id="
        XCTAssertEqual(streams.map(\.url), ["2&stream_id=12", "1&stream_id=11", "2&stream_id=13"].map { base + $0 })
        XCTAssertEqual(streams.map(\.description), ["4K (provider) · Films 4K · MKV", "Films · MKV", "Films · MKV"])
        XCTAssertEqual(found.questions.map(\.streamID), [base + "1&stream_id=11"])
        let question = try XCTUnwrap(found.questions.first)
        let full = full
        _ = await details.details(for: question) { _ in full }
        XCTAssertEqual(question.line(full), "Films · MKV · 1080p · HEVC · EAC3 5.1 · 1h 30m · 8.5 Mbps")
        let again = try find(page())
        XCTAssertEqual(again.groups.first?.streams.map(\.description), ["4K (provider) · Films 4K · MKV", question.line(full), "Films · MKV"])
        XCTAssertTrue(again.questions.isEmpty)
    }

    func testAMeasuredCopyComesFirst() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], copies: ["8": [copy(1, "11", "Films 4K"), copy(2, "12", "Films")]], source)
        let found = try find(page()) { film, copy in
            film.streamID == "8" ? IPTVFilmMeasuredQuality(height: copy.streamID == "12" ? 2_160 : 1_080) : nil
        }
        XCTAssertEqual(found.groups.first?.streams.map(\.description), ["4K measured · Films · MKV", "1080p measured · Films 4K · MKV"])
        XCTAssertTrue(try XCTUnwrap(found.questions.first).streamID.hasSuffix("stream_id=11"))
    }

    func testCopiesWithOneAddressAreOneSource() throws {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], copies: ["8": [copy(1, "11", "Films"), copy(1, "11", "Drama"), copy(2, "11", "Films")]], source)
        let streams = try XCTUnwrap(find(page()).groups.first).streams
        XCTAssertEqual(streams.count, 2)
        XCTAssertEqual(Set(streams.map(\.id)).count, 2)
    }

    // MARK: - Waiting for details

    private func question() throws -> IPTVFilmStreams.Question {
        let source = FilmTestProfile.xtream()
        try profile.save([source])
        try install([film("8")], source)
        return try XCTUnwrap(find(page()).questions.first)
    }

    /// Goes on for `seconds` whatever is cancelled.
    private static func stubborn(_ seconds: Double) async {
        await withCheckedContinuation { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }

    func testAServerThatDoesNotAnswerIsWaitedForOnce() async throws {
        let question = try question(), full = full
        let started = Date()
        let late = await details.details(for: question, longestWait: 0.1) { _ in
            await Self.stubborn(2)
            return full
        }
        XCTAssertNil(late)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        let again = await details.details(for: question) { _ in full }
        XCTAssertNil(again, "not asked a second time")
        XCTAssertTrue(try find(page()).questions.isEmpty)
    }

    func testAFailureCountsAsNothing() async throws {
        let question = try question(), full = full
        let failed = await details.details(for: question) { _ in throw IPTVXtreamError.invalidResponse }
        let again = await details.details(for: question) { _ in full }
        XCTAssertNil(failed)
        XCTAssertNil(again)
    }

    func testACancelledWaitIsAskedAgain() async throws {
        let question = try question(), full = full, details = details!
        let started = Date()
        let task = Task {
            await details.details(for: question) { _ in
                await Self.stubborn(2)
                return full
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        let again = await details.details(for: question) { _ in full }
        XCTAssertEqual(again, full)
    }

    // MARK: - What the badges read

    /// The badges read "4K (provider)" and a category's "UHD" as 4K, and find nothing in a bare container.
    func testTheBadgesReadTheLine() {
        func tags(_ line: String) -> StreamQualityTags {
            StreamQualityTags.parse(stream: NuvioStream(
                url: "http://one.example.com/\(line.count)", name: "Paper Lanterns", description: line, addonName: "IPTV · One",
                filename: "Paper Lanterns.mkv"
            ))
        }
        XCTAssertEqual(tags("4K (provider) · Films · MKV").resolution, 2160)
        XCTAssertEqual(tags("1080p measured · HEVC · E-AC-3 5.1 · Films · MKV").resolution, 1080)
        XCTAssertTrue(tags("1080p measured · HEVC · E-AC-3 5.1 · Films · MKV").isHEVC)
        XCTAssertEqual(tags("MP4").resolution, 0)
        XCTAssertEqual(tags("Films UHD · MKV").resolution, 2160)
        // The category wins over the measured height: the highest word in the text counts.
        XCTAssertEqual(tags("1080p measured · Films UHD · MKV").resolution, 2160)
    }
}
