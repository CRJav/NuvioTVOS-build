import XCTest
@testable import NuvioTV

/// 2.5 T5: the film list and its companion file, read entry by entry. All films, accounts and numbers here are invented.
final class IPTVFilmListReaderTests: XCTestCase {
    private typealias Reader = IPTVFilmListReader

    private struct Films {
        var result = Reader.FilmResult.malformed
        var films: [IPTVFilmEntry] = []
        var accounts: [IPTVFilmAccount] = []
        var copies: [String: [IPTVFilmCopy]] = [:]

        var extras: Reader.Extras? {
            if case .read(_, let extras) = result { return extras }
            return nil
        }
    }

    private struct Companion {
        var result = Reader.CompanionResult.malformed
        var tmdb: [String: IPTVFilmTMDBEntry] = [:]
        var categories: [Int: String] = [:]
        var filmCategories: [String: [Int]] = [:]
    }

    private func films(_ json: String) throws -> Films {
        var read = Films()
        read.result = try Reader.readFilms(from: InputStream(data: Data(json.utf8))) { event in
            switch event {
            case .film(let film): read.films.append(film)
            case .account(let account): read.accounts.append(account)
            case .copies(let streamID, let copies): read.copies[streamID] = copies
            }
        }
        return read
    }

    private func companion(_ json: String) throws -> Companion {
        var read = Companion()
        read.result = try Reader.readCompanion(from: InputStream(data: Data(json.utf8))) { event in
            switch event {
            case .tmdb(let id, let entry): read.tmdb[id] = entry
            case .category(let id, let name): read.categories[id] = name
            case .filmCategories(let streamID, let ids): read.filmCategories[streamID] = ids
            }
        }
        return read
    }

    /// A list with one film and whatever follows its `movies` array.
    private func oneFilm(_ trailer: String) -> String {
        #"{"format":1,"generated":"x","source":"x","count":1,"movies":[[1001,"","Paper Lanterns",2020,"mkv"]]"# + trailer
    }

    // MARK: - Films

    func testAWellFormedListIsReadFilmByFilm() throws {
        let read = try films("""
            {"format":1,"generated":"2026-01-02T00:00:00Z","source":"http://192.168.1.100:8080","count":2,
                "movies":[[1001,"9001","Paper Lanterns",2019,"mkv"],[1002,"","Copper Harbour",0,""]]}
            """)
        XCTAssertEqual(read.result, .read(count: 2, extras: nil))
        XCTAssertNil(read.result.error)
        XCTAssertEqual(read.films, [
            IPTVFilmEntry(streamID: "1001", tmdbID: "9001", name: "Paper Lanterns", year: 2019, containerExtension: "mkv"),
            IPTVFilmEntry(streamID: "1002", tmdbID: nil, name: "Copper Harbour", year: 0, containerExtension: "mp4")
        ])
    }

    func testATMDBNumberOfZeroCountsAsNone() throws {
        let read = try films(#"{"format":1,"count":1,"movies":[[1001,"0","Paper Lanterns",2019,"mkv"]]}"#)
        XCTAssertEqual(read.films.count, 1)
        XCTAssertNil(read.films.first?.tmdbID)
    }

    func testFieldsOfOtherKinds() throws {
        let read = try films(#"{"format":"1","count":3,"movies":[["1001",9001,null,"2019",null],[1002,null,7,2016.0,"ts",1],[true,[],{},null,[]]]}"#)
        XCTAssertEqual(read.films, [
            IPTVFilmEntry(streamID: "1001", tmdbID: "9001", name: "", year: 2019, containerExtension: "mp4"),
            IPTVFilmEntry(streamID: "1002", tmdbID: nil, name: "7", year: 0, containerExtension: "ts"),
            IPTVFilmEntry(streamID: "true", tmdbID: nil, name: "", year: 0, containerExtension: "mp4")
        ])
    }

    func testACountThatDoesNotMatchIsAFailureAfterTheFilmsWereHandedOn() throws {
        let read = try films(#"{"format":1,"count":5,"movies":[[1,"","A",0,"mkv"]],"copies_status":"ok"}"#)
        XCTAssertEqual(read.result, .countMismatch(declared: 5, actual: 1))
        XCTAssertEqual(read.films.count, 1)
        XCTAssertEqual(read.result.error, .unreadable("movies count (1) did not match the declared count (5)"))
    }

    func testHeadersThatAreRefused() throws {
        for json in [
            #"{"format":2,"generated":"x","source":"x","count":0,"movies":[]}"#,
            #"{"count":0,"movies":[]}"#,
            #"{"format":1,"movies":[]}"#,
            #"{"format":1,"count":"many","movies":[]}"#,
            #"{"format":1,"movies":[],"count":0}"#,
            #"{"format":1,"count":0}"#,
            #"{"format":1,"count":0,"movies":null}"#,
            #"{"format":1,"count":0,"note":"\#(String(repeating: "x", count: 8_192))","movies":[]}"#,
            "[]", "", "no json"
        ] {
            XCTAssertEqual(try films(json).result, .malformed, String(json.prefix(60)))
        }
        XCTAssertEqual(Reader.FilmResult.malformed.error, .unreadable("malformed VOD index"))
    }

    func testAHeaderWithUnknownKeysIsRead() throws {
        let read = try films(#"{"note":{"a":["]}",{"b":"\""}],"c":-1.5e+3},"count":0,"format":1,"movies":[ ]}"#)
        XCTAssertEqual(read.result, .read(count: 0, extras: nil))
    }

    func testABadRowMakesTheListMalformed() throws {
        for row in [#"[1,"","A",2020]"#, #"[null,"","A",2020,"mkv"]"#, #"[[1],"","A",2020,"mkv"]"#, "7", #"{"id":1}"#,
                    #"[1,"","A",2020,"mkv",]"#, #"[1,"","A",02020,"mkv"]"#, #"[1,"","A\q",2020,"mkv"]"#, #"[1,"",A,2020,"mkv"]"#] {
            XCTAssertEqual(try films(#"{"format":1,"count":1,"movies":["# + row + "]}").result, .malformed, row)
        }
    }

    func testARowHasABound() throws {
        func list(rowBytes: Int) -> String {
            let frame = #"[1,"","",2020,"mkv"]"#
            let name = String(repeating: "n", count: rowBytes - frame.utf8.count)
            return #"{"format":1,"count":1,"movies":[[1,"",""# + name + #"",2020,"mkv"]]}"#
        }
        XCTAssertEqual(try films(list(rowBytes: 8_192)).result, .read(count: 1, extras: nil))
        XCTAssertEqual(try films(list(rowBytes: 8_193)).result, .malformed)
    }

    func testATruncatedListIsMalformedWhereverItEnds() throws {
        let whole = oneFilm("")
        for length in 0..<whole.utf8.count {
            XCTAssertEqual(try films(String(whole.prefix(length))).result, .malformed, "\(length)")
        }
    }

    func testEscapesAndRawLetters() throws {
        let read = try films(#"{"format":1,"count":3,"movies":[[1,"","Caf\u00e9 \"Lumen\" \\ \/ \ud83c\udfac",0,"mkv"],[2,"","Café 映画 🎬",0,"mkv"],[3,"","\ud83cx\udfac\ud83c\n",0,"mkv"]]}"#)
        XCTAssertEqual(read.films.map(\.name), ["Café \"Lumen\" \\ / 🎬", "Café 映画 🎬", "\u{FFFD}x\u{FFFD}\u{FFFD}\n"])
    }

    /// The reader's buffer is 64 KB: its edge is moved through every byte of a row and of a copy.
    func testTheBufferEdgeMayFallAnywhere() throws {
        let start = #"{"format":1,"count":1,"movies":["#
        let row = #"[1001,"9001","é🎬\u00e9\ud83c\udfac\n",2019,"mkv"]"#
        let trailer = #","copies":{"1001":[[7,"2001","mkv","Ñandú \u00f1"]]},"copies_status":"ok"}"#
        for before in 0...row.utf8.count {
            let gap = String(repeating: " ", count: 65_536 - before - start.utf8.count)
            let read = try films(start + gap + row + "]" + trailer)
            XCTAssertEqual(read.films.map(\.name), ["é🎬é🎬\n"], "\(before)")
            XCTAssertEqual(read.extras?.copiesStatus, "ok", "\(before)")
        }
        for before in 0...trailer.utf8.count {
            let gap = String(repeating: " ", count: 65_536 - before - start.utf8.count - row.utf8.count - 1)
            let read = try films(start + row + "]" + gap + trailer)
            XCTAssertEqual(read.copies["1001"]?.map(\.category), ["Ñandú ñ"], "\(before)")
        }
    }

    // MARK: - Accounts and copies

    func testAListWithoutAccountsAndCopiesHasNoExtras() throws {
        let read = try films(oneFilm("}"))
        XCTAssertEqual(read.result, .read(count: 1, extras: nil))
        XCTAssertEqual(read.films.map(\.name), ["Paper Lanterns"])
    }

    func testAccountsAndCopiesAfterTheFilms() throws {
        let read = try films(oneFilm(
            #","accounts":{"7":{"name":"Harbour One","priority":4},"8":{"name":"Meadow Two","priority":2}},"#
            + #""copies":{"1001":[[7,"2001","mkv","Science Fiction"],[7,"2002","mkv","4K Movies (No Requests)"],"#
            + #"[8,"2003","mkv","Staff Picks"],[8,"2004","mp4","Fresh Reels"]]},"copies_status":"ok"}"#
        ))
        XCTAssertEqual(read.result, .read(count: 1, extras: .init(copiesStatus: "ok")))
        XCTAssertEqual(read.accounts, [
            IPTVFilmAccount(id: 7, name: "Harbour One", priority: 4), IPTVFilmAccount(id: 8, name: "Meadow Two", priority: 2)
        ])
        // The server's own order, never sorted here.
        XCTAssertEqual(read.copies["1001"], [
            IPTVFilmCopy(accountID: 7, streamID: "2001", containerExtension: "mkv", category: "Science Fiction"),
            IPTVFilmCopy(accountID: 7, streamID: "2002", containerExtension: "mkv", category: "4K Movies (No Requests)"),
            IPTVFilmCopy(accountID: 8, streamID: "2003", containerExtension: "mkv", category: "Staff Picks"),
            IPTVFilmCopy(accountID: 8, streamID: "2004", containerExtension: "mp4", category: "Fresh Reels")
        ])
    }

    func testTheTrailersKeysComeInAnyOrderAndUnknownOnesAreSkipped() throws {
        let read = try films(oneFilm(
            #", "copies_status":"ok","future_key":{"nested":[true,null,{"a":"}"}]},"copies":{},"accounts":{"7":{"name":"Harbour One"}} } "#
        ))
        XCTAssertEqual(read.extras, .init(copiesStatus: "ok"))
        XCTAssertEqual(read.accounts, [IPTVFilmAccount(id: 7, name: "Harbour One", priority: 0)])
        XCTAssertTrue(read.copies.isEmpty)
    }

    func testBadAccountsAndCopiesAreLeftOut() throws {
        let read = try films(oneFilm(
            #","accounts":{"x":{"name":"A"},"7":[],"8":{"priority":1}},"copies":{"1":[[7,"2001","mkv"],["x","2001","mkv","A"],"#
            + #"[7,"","mkv","A"],7],"2":{},"3":[[7,2001,"",null],[8]]}}"#
        ))
        XCTAssertEqual(read.extras, .init(copiesStatus: nil))
        XCTAssertTrue(read.accounts.isEmpty)
        XCTAssertEqual(read.copies, ["3": [IPTVFilmCopy(accountID: 7, streamID: "2001", containerExtension: "mkv", category: "")]])
    }

    func testAnAccentedCategoryIsReadAsUTF8() throws {
        let read = try films(oneFilm(#","accounts":{},"copies":{"1001":[[7,"2001","mkv","Cine Ñandú"]]},"copies_status":"ok"}"#))
        XCTAssertEqual(read.copies["1001"]?.map(\.category), ["Cine Ñandú"])
    }

    func testAStatusThatReportsAFailureIsPassedOn() throws {
        let read = try films(oneFilm(#","accounts":{},"copies":{},"copies_status":"missing: query timed out"}"#))
        XCTAssertEqual(read.extras?.copiesStatus, "missing: query timed out")
        XCTAssertTrue(read.copies.isEmpty)
    }

    func testABrokenTrailerCostsOnlyTheCopies() throws {
        let whole = #","accounts":{"7":{"name":"Harbour One"}},"copies":{"1001":[[7,"2001","mkv","é"]]},"copies_status":"ok"}"#
        XCTAssertNotNil(try films(oneFilm(whole)).extras)
        var trailers = (0..<whole.count).map { String(whole.prefix($0)) }
        trailers += [
            whole + "}", whole + " x", #""accounts":{}}"#, #","accounts":{},}"#, #","accounts":{]}"#, #","copies":{"1001":[[7,]]}}"#,
            #","copies_status":"\#(String(repeating: "x", count: 256 * 1024))"}"#,
            #","note":"\#(String(repeating: "x", count: 8 * 1024 * 1024))"}"#
        ]
        for trailer in trailers {
            let read = try films(oneFilm(trailer))
            XCTAssertEqual(read.result, .read(count: 1, extras: nil), String(trailer.suffix(40)))
            XCTAssertEqual(read.films.count, 1)
        }
    }

    // MARK: - The companion file

    func testTheCompanionsThreeMaps() throws {
        let read = try companion("""
            {"format":1,"generated":"2026-01-02T00:00:00","tmdb_status":"ok",
             "tmdb":{"9001":["en",[12,28],8.1,120.5],"9002":[null,[],null,null]},
             "categories_status":"ok",
             "categories":{"1":"Action","2":"4K Movies (No Requests)"},
             "movie_categories":{"1001":[1,2],"1002":[2,2,1]}}
            """)
        XCTAssertEqual(read.result, .read(tmdbStatus: "ok", categoriesStatus: "ok"))
        XCTAssertNil(read.result.error)
        XCTAssertEqual(read.tmdb, [
            "9001": IPTVFilmTMDBEntry(originalLanguage: "en", genreIDs: [12, 28], rating: 8.1, popularity: 120.5),
            "9002": IPTVFilmTMDBEntry(originalLanguage: nil, genreIDs: [], rating: nil, popularity: nil)
        ])
        XCTAssertEqual(read.categories, [1: "Action", 2: "4K Movies (No Requests)"])
        XCTAssertEqual(read.filmCategories, ["1001": [1, 2], "1002": [1, 2]])
    }

    func testBadCompanionEntriesAreLeftOut() throws {
        let read = try companion("""
            {"format":1,"tmdb":{"1":["en"],"2":["en",[1],5.0,2.0]," ":["en",[],1,1],"3":7,"4":["",[1,"x",null],"7.5",1e999]},
             "categories":{"x":"Action","1":" ","2":null,"3":"Drama"},
             "movie_categories":{"1001":[],"1002":["x"],"":[1],"1003":7,"1004":[3,"1"]}}
            """)
        XCTAssertEqual(read.result, .read(tmdbStatus: "missing: absent", categoriesStatus: "missing: absent"))
        XCTAssertEqual(read.tmdb, [
            "2": IPTVFilmTMDBEntry(originalLanguage: "en", genreIDs: [1], rating: 5, popularity: 2),
            "4": IPTVFilmTMDBEntry(originalLanguage: nil, genreIDs: [1], rating: 7.5, popularity: nil)
        ])
        XCTAssertEqual(read.categories, [3: "Drama"])
        XCTAssertEqual(read.filmCategories, ["1004": [1, 3]])
    }

    func testTheCompanionsOwnStatusesArePassedOn() throws {
        let read = try companion("""
            {"format":1,"generated":"x","tmdb_status":"missing: no token",
             "tmdb":{},"categories_status":"missing: timeout","categories":{},"movie_categories":{}}
            """)
        XCTAssertEqual(read.result, .read(tmdbStatus: "missing: no token", categoriesStatus: "missing: timeout"))
        XCTAssertTrue(read.tmdb.isEmpty)
    }

    func testCompanionFilesThatAreRefused() throws {
        let long = String(repeating: "x", count: 256 * 1024)
        for json in [
            #"{"format":2,"tmdb_status":"ok","tmdb":{},"categories_status":"ok","categories":{},"movie_categories":{}}"#,
            #"{"tmdb_status":"ok","tmdb":{}}"#,
            "[1,2,3]",
            #"{"format":1} x"#,
            #"{"format":1,"note":[1 2]}"#,
            #"{"format":1,"note":\#(String(repeating: "[", count: 33))\#(String(repeating: "]", count: 33))}"#,
            #"{"format":1,"categories":{"1":"\#(long)"}}"#
        ] {
            XCTAssertEqual(try companion(json).result, .malformed, String(json.prefix(60)))
        }
        // The bound is for what is kept, not for what is skipped.
        XCTAssertNil(try companion(#"{"format":1,"note":"\#(long)"}"#).result.error)
        XCTAssertEqual(Reader.CompanionResult.malformed.error, .unreadable("malformed tmdb index"))
    }

    func testAWrongFormatEndsTheReadAtOnce() throws {
        let read = try companion(#"{"format":2,"categories":{"1":"Action"}}"#)
        XCTAssertEqual(read.result, .malformed)
        XCTAssertTrue(read.categories.isEmpty)
    }

    func testATruncatedCompanionIsMalformedWhereverItEnds() throws {
        let whole = #"{"format":1,"tmdb":{"9001":["en",[12],8.1,1e2]},"categories":{"1":"Ñandú"},"movie_categories":{"1001":[1]}}"#
        XCTAssertNil(try companion(whole).result.error)
        for length in 0..<whole.count {
            XCTAssertEqual(try companion(String(whole.prefix(length))).result, .malformed, "\(length)")
        }
    }

    // MARK: - Files and errors

    func testBothReadersTakeAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("films-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(oneFilm("}").utf8).write(to: url)
        XCTAssertEqual(try Reader.readFilms(at: url) { _ in }, .read(count: 1, extras: nil))
        try Data(#"{"format":1,"tmdb_status":"ok"}"#.utf8).write(to: url)
        XCTAssertEqual(try Reader.readCompanion(at: url) { _ in }, .read(tmdbStatus: "ok", categoriesStatus: "missing: absent"))
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(try Reader.readFilms(at: url) { _ in }, .malformed)
    }

    func testAnErrorOfTheCallerGoesOutUnchangedAndEndsTheRead() throws {
        struct Stop: Error, Equatable { let after: Int }
        func stopping(after count: Int, _ json: String) -> (handedOn: Int, error: Stop?) {
            var handedOn = 0
            do {
                _ = try Reader.readFilms(from: InputStream(data: Data(json.utf8))) { _ in
                    handedOn += 1
                    if handedOn == count { throw Stop(after: count) }
                }
            } catch { return (handedOn, error as? Stop) }
            return (handedOn, nil)
        }
        let json = oneFilm(#","accounts":{"7":{"name":"A"},"8":{"name":"B"}},"copies_status":"ok"}"#)
        for count in 1...3 {
            let stopped = stopping(after: count, json)
            XCTAssertEqual(stopped.handedOn, count)
            XCTAssertEqual(stopped.error, Stop(after: count))
        }
        XCTAssertThrowsError(try Reader.readCompanion(
            from: InputStream(data: Data(#"{"format":1,"categories":{"1":"Action"}}"#.utf8))
        ) { _ in throw Stop(after: 1) }) { XCTAssertEqual($0 as? Stop, Stop(after: 1)) }
    }

    func testTheQuestionForAChangedList() {
        XCTAssertEqual(
            Reader.validatorHeaders(etag: "\"abc\"", lastModified: "Fri, 2 Jan 2026 00:00:00 GMT"),
            ["If-None-Match": "\"abc\"", "If-Modified-Since": "Fri, 2 Jan 2026 00:00:00 GMT"]
        )
        XCTAssertEqual(Reader.validatorHeaders(etag: nil, lastModified: nil), [:])
    }

    func testTheServersAnswer() {
        XCTAssertEqual(Reader.answer(status: 304), .notModified)
        XCTAssertEqual(Reader.answer(status: 200), .body)
        XCTAssertEqual(Reader.answer(status: 299), .body)
        // The companion file before its first run: a failure like any other.
        XCTAssertEqual(Reader.answer(status: 404), .failure(.http(404)))
        XCTAssertEqual(Reader.answer(status: 503), .failure(.http(503)))
    }

    func testTheErrorsWordsAndWhetherToTryAgain() {
        XCTAssertEqual(IPTVFilmListError.invalidAddress.message, "Invalid movie list address")
        XCTAssertEqual(IPTVFilmListError.unreachable.message, "Movie list server unreachable")
        XCTAssertEqual(IPTVFilmListError.http(404).message, "Movie list server returned HTTP 404")
        XCTAssertEqual(IPTVFilmListError.unreadable("detail").message, "Movie list could not be read")
        XCTAssertTrue(IPTVFilmListError.unreachable.isTransient)
        XCTAssertTrue(IPTVFilmListError.http(500).isTransient)
        XCTAssertFalse(IPTVFilmListError.http(404).isTransient)
        XCTAssertFalse(IPTVFilmListError.invalidAddress.isTransient)
        XCTAssertFalse(IPTVFilmListError.unreadable("detail").isTransient)
    }
}
