import XCTest
@testable import NuvioTV

/// 2.5 T6: a server's own film list, the answer to `get_vod_streams`. All films are invented.
final class IPTVFilmServerListTests: XCTestCase {
    private func read(_ text: String) throws -> (IPTVFilmListReader.ServerListResult, [IPTVFilmEntry]) {
        var films: [IPTVFilmEntry] = []
        let result = try IPTVFilmListReader.readServerList(from: InputStream(data: Data(text.utf8))) { films.append($0) }
        return (result, films)
    }

    private func film(_ fields: String) throws -> IPTVFilmEntry? { try read("[{\(fields)}]").1.first }

    func testFieldsAsNumbersOrTexts() throws {
        let (result, films) = try read("""
            [{"num":1,"name":"Amber","stream_id":7,"tmdb_id":55,"year":"1999","container_extension":" MKV ","added":"1"},
             {"name":"Copper","stream_id":"8","tmdb":" 56 ","year":2001,"direct_source":{"a":[1]}}]
            """)
        XCTAssertEqual(result, .read(count: 2))
        XCTAssertEqual(films, [
            IPTVFilmEntry(streamID: "7", tmdbID: "55", name: "Amber", year: 1999, containerExtension: "mkv"),
            IPTVFilmEntry(streamID: "8", tmdbID: "56", name: "Copper", year: 2001, containerExtension: "mp4")
        ])
    }

    func testTheYearComesFromTheTitleWhenThereIsNone() throws {
        XCTAssertEqual(try film(#""stream_id":1,"name":"Amber (1987)""#)?.year, 1987)
        XCTAssertEqual(try film(#""stream_id":1,"name":"Amber - 1987","year":"0""#)?.year, 1987)
        XCTAssertEqual(try film(#""stream_id":1,"name":"Amber (1987)","year":-4"#)?.year, 1987)
        XCTAssertEqual(try film(#""stream_id":1,"name":"Amber (1987)","year":2020"#)?.year, 2020)
        XCTAssertEqual(try film(#""stream_id":1,"name":"Amber","year":"soon""#)?.year, 0)
    }

    func testMissingFields() throws {
        XCTAssertEqual(
            try film(#""stream_id":1,"name":null,"container_extension":"""#),
            IPTVFilmEntry(streamID: "1", tmdbID: nil, name: "", year: 0, containerExtension: "mp4")
        )
    }

    func testTheTMDBIDIsTakenFromTheFirstFieldThatHasOne() throws {
        XCTAssertEqual(try film(#""stream_id":1,"tmdb_id":null,"tmdb":"5""#)?.tmdbID, "5")
        XCTAssertEqual(try film(#""stream_id":1,"tmdb_id":"4","tmdb":"5""#)?.tmdbID, "4")
        // As on Android: an empty or zero first field is not skipped.
        XCTAssertNil(try film(#""stream_id":1,"tmdb_id":"","tmdb":"5""#)?.tmdbID)
        XCTAssertNil(try film(#""stream_id":1,"tmdb_id":0"#)?.tmdbID)
    }

    func testElementsWithoutAFilmAreSkipped() throws {
        let (result, films) = try read(#"[1, null, "x", [], {"name":"No id"}, {"stream_id":null}, {"stream_id":3}]"#)
        XCTAssertEqual(result, .read(count: 1))
        XCTAssertEqual(films.map(\.streamID), ["3"])
    }

    func testNoFilms() throws {
        XCTAssertEqual(try read(" [ ] ").0, .read(count: 0))
        XCTAssertEqual(try read(#" {"user_info":{"auth":0}}"#).0, .read(count: 0))
    }

    func testBrokenAnswers() throws {
        for text in ["", "  ", "<html>", "null", "[", "[1", "[1,]", "[1 2]", "[,]", #"[{"stream_id":1}"#, "[] x", #"[{"stream_id":1},{"str"#] {
            XCTAssertEqual(try read(text).0, .malformed, text)
        }
        XCTAssertEqual(IPTVFilmListReader.ServerListResult.malformed.error?.message, "Movie list could not be read")
        XCTAssertNil(IPTVFilmListReader.ServerListResult.read(count: 1).error)
    }

    func testOneElementMayNotBeTooLong() throws {
        func list(_ bytes: Int) -> String { #"[{"stream_id":1},{"stream_id":2,"plot":""# + String(repeating: "x", count: bytes) + "\"}]" }
        XCTAssertEqual(try read(list(200 * 1024)).0, .read(count: 2))
        XCTAssertEqual(try read(list(256 * 1024)).0, .malformed)
    }

    func testTheCallersErrorGoesOut() {
        struct Stop: Error {}
        let stream = InputStream(data: Data(#"[{"stream_id":1}]"#.utf8))
        XCTAssertThrowsError(try IPTVFilmListReader.readServerList(from: stream) { _ in throw Stop() }) { XCTAssertTrue($0 is Stop) }
    }

    func testAMissingFileIsMalformed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("missing-\(UUID().uuidString)")
        XCTAssertEqual(try IPTVFilmListReader.readServerList(at: url) { _ in }, .malformed)
    }

    func testTheRedirectError() {
        XCTAssertEqual(IPTVFilmListError.redirected.message, "Movie list server redirected to another server")
        XCTAssertFalse(IPTVFilmListError.redirected.isTransient)
    }
}
