import XCTest
@testable import NuvioTV

/// 2.5 T5: the order in which a film's copies are offered, and the address of one copy. All numbers are invented.
final class IPTVFilmCopiesTests: XCTestCase {
    private let scienceFiction = copy(7, "2001", "Science Fiction")
    private let labelled4K = copy(7, "2002", "4K Movies (No Requests)")
    private let staffPicks = copy(8, "2003", "Staff Picks")
    private let freshReels = copy(8, "2004", "Fresh Reels")

    private static func copy(_ accountID: Int, _ streamID: String, _ category: String) -> IPTVFilmCopy {
        IPTVFilmCopy(accountID: accountID, streamID: streamID, containerExtension: "mkv", category: category)
    }

    func testTheCopyLabelled4KComesFirstAndTheRestKeepsItsOrder() {
        XCTAssertEqual(
            IPTVFilmCopies.ordered([scienceFiction, labelled4K, staffPicks, freshReels]),
            [labelled4K, scienceFiction, staffPicks, freshReels]
        )
    }

    func testWithoutA4KLabelNothingMoves() {
        let copies = [scienceFiction, staffPicks, freshReels]
        XCTAssertEqual(IPTVFilmCopies.ordered(copies), copies)
        XCTAssertEqual(IPTVFilmCopies.ordered([]), [])
    }

    func testSeveral4KLabelsKeepTheirOrder() {
        let copies = [Self.copy(1, "1", "UHD"), Self.copy(2, "2", "4K")]
        XCTAssertEqual(IPTVFilmCopies.ordered(copies), copies)
    }

    func testA4KLabelIsAWholeWord() {
        for category in ["4K Movies (No Requests)", "UHD", "uhd", "2160p Shelf", "2160", "Shelf|4k|New", "é4Ké"] {
            XCTAssertTrue(IPTVFilmCopies.looksLike4K(category: category), category)
        }
        for category in ["Staff Picks", "a4kb", "4Kids", "21600", "", "FUHD"] {
            XCTAssertFalse(IPTVFilmCopies.looksLike4K(category: category), category)
        }
    }

    func testAMeasuredHeightBeatsTheLabel() {
        let copies = [scienceFiction, labelled4K, staffPicks, freshReels]
        // Measured as 4K under an ordinary label; the 4K label measured small and falls back into the rest.
        let heights = [staffPicks.streamID: 2_000, labelled4K.streamID: 1_080]
        XCTAssertEqual(
            IPTVFilmCopies.ordered(copies) { heights[$0.streamID] }, [staffPicks, scienceFiction, labelled4K, freshReels]
        )
        XCTAssertEqual(
            IPTVFilmCopies.ordered(copies) { $0 == freshReels ? 2_160 : nil }, [freshReels, labelled4K, scienceFiction, staffPicks]
        )
        XCTAssertEqual(
            IPTVFilmCopies.ordered(copies) { $0 == freshReels ? 1_999 : nil }, [labelled4K, scienceFiction, staffPicks, freshReels]
        )
        XCTAssertEqual(IPTVFilmCopies.ordered(copies) { _ in nil }, IPTVFilmCopies.ordered(copies))
    }

    func testTheAddressNamesTheAccountAndTheCopy() {
        XCTAssertEqual(
            IPTVFilmCopies.address("http://192.168.1.100/movie/u/p/1001.mkv", accountID: 7, streamID: "2002"),
            "http://192.168.1.100/movie/u/p/1001.mkv?m3u_account_id=7&stream_id=2002"
        )
    }

    func testAnUnusualStreamNumberIsEncoded() {
        XCTAssertEqual(
            IPTVFilmCopies.address("x", accountID: 7, streamID: "a b"), "x?m3u_account_id=7&stream_id=a%20b"
        )
        XCTAssertEqual(
            IPTVFilmCopies.address("x", accountID: 7, streamID: "A.-*_~+&é/"),
            "x?m3u_account_id=7&stream_id=A.-*_%7E%2B%26%C3%A9%2F"
        )
    }
}
