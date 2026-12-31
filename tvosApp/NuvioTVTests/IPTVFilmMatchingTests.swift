import XCTest
@testable import NuvioTV

/// 2.5 T5: titles as a comparison key and as shown, and which stored films are the film of a page. All titles are invented,
/// except the few that show a kept quirk.
final class IPTVFilmMatchingTests: XCTestCase {
    private func key(_ title: String) -> String { IPTVFilmTitle.normalized(title) }

    // MARK: - The comparison key

    func testCaseAccentsAndPunctuation() {
        XCTAssertEqual(key("Élan Vert"), "elan vert")
        XCTAssertEqual(key("E\u{301}lan Vert"), "elan vert")
        XCTAssertEqual(key("ÉLAN VERT"), "elan vert")
        XCTAssertEqual(key("Elan-Vert: 2!"), "elan vert 2")
        XCTAssertEqual(key("  "), "")
        XCTAssertNotEqual(key("Elan Vert"), key("Elan Vert 2"))
    }

    func testBracketedTags() {
        for title in ["Elan Vert [EN]", "Elan Vert (4K)", "[hd] Elan Vert", "Elan [Multi] Vert", "Elan Vert [1080p)", "Elan Vert (Dubbed)"] {
            XCTAssertEqual(key(title), "elan vert", title)
        }
        XCTAssertEqual(key("Elan Vert [Uncut]"), "elan vert uncut")
        XCTAssertEqual(key("Elan Vert [EN"), "elan vert en")
    }

    func testLanguagePrefixes() {
        for title in ["EN - Elan Vert", "MULTI - Elan Vert", "ENG - Elan Vert", "eng-Elan Vert", "4K EN - Elan Vert"] {
            XCTAssertEqual(key(title), "elan vert", title)
        }
        XCTAssertEqual(key("ENGLISH - Elan"), "english elan")
        XCTAssertEqual(key(" EN - Elan"), "en elan")
    }

    func testAYearAtTheEnd() {
        for title in ["Elan Vert (2016)", "Elan Vert - 2016", "Elan Vert [EN] (2016)", "Elan Vert (2016) [EN]", "Elan Vert -2016 "] {
            XCTAssertEqual(key(title), "elan vert", title)
        }
        XCTAssertEqual(key("Elan Vert 2016"), "elan vert 2016")
        XCTAssertEqual(key("Elan (2016) Vert"), "elan 2016 vert")
    }

    func testALeading4K() {
        XCTAssertEqual(key("4K Elan Vert"), "elan vert")
        XCTAssertEqual(key("4K - Elan Vert"), "elan vert")
    }

    func testAndroidsQuirksAreKept() {
        XCTAssertEqual(key("Strøm"), "str m")
        XCTAssertEqual(key("Лодка"), "")
        XCTAssertEqual(key("4Kings"), "ings")
        XCTAssertEqual(key("De-Lovely"), "lovely")
    }

    // MARK: - The title as shown

    func testOnlyAListPrefixGoes() {
        XCTAssertEqual(IPTVFilmTitle.cleanedForDisplay(" EN - Élan: Vert (2024) "), "Élan: Vert (2024)")
        XCTAssertEqual(IPTVFilmTitle.cleanedForDisplay("EN-TOP - 42. Élan: Vert (2024)"), "Élan: Vert (2024)")
        XCTAssertEqual(IPTVFilmTitle.cleanedForDisplay("ENG - Elan"), "Elan")
        XCTAssertEqual(IPTVFilmTitle.cleanedForDisplay("EN - 12345. Elan"), "12345. Elan")
        for title in ["It - Chapter Two", "En - Elan", "X-Elan", "EN-Elan", "EN -Elan", "EN-top - Elan", "EN-ABCDEFGHIJK - Elan", "Elan [EN]"] {
            XCTAssertEqual(IPTVFilmTitle.cleanedForDisplay(title), title)
        }
    }

    func testTheYearInATitle() {
        XCTAssertEqual(IPTVFilmTitle.trailingYear(in: "Elan Vert (2016)"), 2016)
        XCTAssertEqual(IPTVFilmTitle.trailingYear(in: "Elan Vert - 2016 "), 2016)
        for title in ["Elan Vert", "Elan Vert 2016", "Elan Vert (2016", "Elan Vert 2016)", "Elan - 12016", "2016", ""] {
            XCTAssertNil(IPTVFilmTitle.trailingYear(in: title), title)
        }
    }

    // MARK: - Which films match

    private func candidate(_ streamID: String, tmdbID: String?, _ title: String, year: Int) -> IPTVFilmCandidate {
        IPTVFilmCandidate(
            providerID: UUID(), streamID: streamID, providerName: "My TV", tmdbID: tmdbID, title: title,
            normTitle: key(title), year: year, containerExtension: "mkv"
        )
    }

    private func matches(_ candidates: [IPTVFilmCandidate], tmdbID: String?, year: Int?) -> [String] {
        IPTVFilmMatching.matches(candidates, tmdbID: tmdbID, normalizedTitle: key("Elan Vert"), year: year).map(\.streamID)
    }

    func testTheTMDBNumberComesFirst() {
        let films = [candidate("a", tmdbID: "123", "Elan Vert", year: 2016), candidate("b", tmdbID: nil, "Elan Vert", year: 2016)]
        XCTAssertEqual(matches(films, tmdbID: " 123 ", year: 2016), ["a"])
    }

    func testTitleAndYearWhenNoNumberMatches() {
        let films = [candidate("a", tmdbID: "987", "Copper Harbour", year: 2016), candidate("b", tmdbID: nil, "Elan Vert [EN]", year: 2016)]
        XCTAssertEqual(matches(films, tmdbID: "123", year: 2016), ["b"])
        XCTAssertEqual(matches(films, tmdbID: "123", year: 2017), [])
    }

    func testAnUnknownYearNeverMatchesByTitle() {
        let known = [candidate("a", tmdbID: nil, "Elan Vert", year: 2016)]
        XCTAssertEqual(matches(known, tmdbID: nil, year: 0), [])
        XCTAssertEqual(matches(known, tmdbID: nil, year: nil), [])
        let unknown = [candidate("a", tmdbID: nil, "Elan Vert", year: 0)]
        XCTAssertEqual(matches(unknown, tmdbID: nil, year: 2016), [])
        XCTAssertEqual(matches(unknown, tmdbID: nil, year: 0), [])
    }

    func testACandidateWithAnotherNumberIsAnotherFilm() {
        let films = [candidate("a", tmdbID: "987", "Elan Vert", year: 2016)]
        XCTAssertEqual(matches(films, tmdbID: "123", year: 2016), [])
        // A page without a number has nothing to compare it with.
        XCTAssertEqual(matches(films, tmdbID: nil, year: 2016), ["a"])
        XCTAssertEqual(matches(films, tmdbID: " ", year: 2016), ["a"])
    }

    func testEveryProvidersCopyOfTheFilmMatches() {
        let films = [candidate("a", tmdbID: "123", "Elan Vert", year: 2016), candidate("b", tmdbID: "123", "Elan Vert", year: 2016)]
        XCTAssertEqual(matches(films, tmdbID: "123", year: 2016), ["a", "b"])
    }

    func testATitleWithoutLatinLettersNeverMatchesByTitle() {
        let films = [candidate("a", tmdbID: nil, "Лодка", year: 2016)]
        XCTAssertTrue(IPTVFilmMatching.matches(films, tmdbID: nil, normalizedTitle: key("Лодка"), year: 2016).isEmpty)
    }
}
