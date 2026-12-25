import XCTest
@testable import NuvioTV

/// 2.4 T99: Test Mode's links: a fixed list, everything else refused, and nothing at all with the mode off.
final class TestModeLinkTests: XCTestCase {
    private func route(_ text: String, isOn: Bool = true) throws -> TestModeLink.Route {
        TestModeLink.route(try XCTUnwrap(URL(string: text), text), isOn: isOn)
    }

    func testEveryLinkParses() throws {
        XCTAssertEqual(try route("nuvio://test/profile?n=2"), .go(.profile(2)))
        XCTAssertEqual(try route("nuvio://test/live?folder=My%20TV"), .go(.live(folder: "My TV")))
        XCTAssertEqual(try route("nuvio://test/play?channel=News%20%26%20Sport"), .go(.play(channel: "News & Sport")))
        XCTAssertEqual(try route("nuvio://test/multiview?channel=One"), .go(.multiview(channel: "One")))
        XCTAssertEqual(try route("nuvio://test/recordings"), .go(.recordings))
        XCTAssertEqual(try route("nuvio-tv://test/diagnostics"), .go(.diagnostics))
        XCTAssertEqual(try route("NUVIO://TEST/recordings"), .go(.recordings))
    }

    func testBadParametersAreRefused() throws {
        let links: [(String, TestModeLink.Kind)] = [
            ("nuvio://test/profile", .profile), ("nuvio://test/profile?n=", .profile), ("nuvio://test/profile?n", .profile),
            ("nuvio://test/profile?n=0", .profile), ("nuvio://test/profile?n=-1", .profile),
            ("nuvio://test/profile?n=+1", .profile), ("nuvio://test/profile?n=01", .profile),
            ("nuvio://test/profile?n=1.0", .profile), ("nuvio://test/profile?n=x", .profile),
            ("nuvio://test/profile?n=99999999999999999999", .profile),
            ("nuvio://test/profile?n=1&n=2", .profile), ("nuvio://test/profile?n=1&pin=0000", .profile),
            ("nuvio://test/profile?N=1", .profile), ("nuvio://test/profile?n=1#x", .profile),
            ("nuvio://test/live", .live), ("nuvio://test/live?folder=%20", .live), ("nuvio://test/live?channel=One", .live),
            ("nuvio://test/play?folder=One", .play), ("nuvio://test/play?channel=One&channel=Two", .play),
            ("nuvio://test/multiview?channel=", .multiview), ("nuvio://test/recordings?n=1", .recordings),
            ("nuvio://test/diagnostics?export=1", .diagnostics), ("nuvio://test/diagnostics#export", .diagnostics),
        ]
        for (text, kind) in links {
            XCTAssertEqual(try route(text), .refused(kind, .badParameter), text)
        }
    }

    func testAnythingElseIsUnknown() throws {
        for text in [
            "nuvio://test", "nuvio://test/", "nuvio://test/delete?channel=One", "nuvio://test/Play?channel=One",
            "nuvio://test/play/One", "nuvio://test/play/?channel=One", "nuvio://test//play?channel=One",
            "nuvio://test:80/recordings", "nuvio://user@test/recordings", "nuvio:///test/recordings",
            "nuvio:/test/recordings", "nuvio:test/recordings", "com.nuvio.app.tv://test/recordings",
        ] {
            XCTAssertEqual(try route(text), .refused(nil, .unknown), text)
        }
    }

    func testOffDropsEveryTestLink() throws {
        for text in [
            "nuvio://test/profile?n=1", "nuvio://test/profile/x", "nuvio://test", "nuvio://test/nonsense", "NUVIO://TEST/x",
            "nuvio-tv://test/play?channel=One", "com.nuvio.app.tv://test/x", "nuvio:///test/x", "nuvio:/TEST/x",
            "nuvio:test/x", "nuvio://user@test:80/x",
        ] {
            XCTAssertEqual(try route(text, isOn: false), .dropped, text)
        }
    }

    func testOtherLinksAreNotTestLinks() throws {
        for text in [
            "nuvio://meta?type=movie&id=tt0111161", "nuvio://details/movie/test", "nuvio:///meta/test",
            "nuvio-tv://continue-watching?id=test", "nuvio://addon?url=https://example.com/test/manifest.json",
            "stremio://test/manifest.json", "https://test/play?channel=One", "nuvio://testing/x", "nuvio://contest/x",
        ] {
            XCTAssertEqual(try route(text), .notTest, text)
            XCTAssertEqual(try route(text, isOn: false), .notTest, text)
        }
    }

    func testPickNeedsTheWholeName() {
        typealias Candidate = TestModeLink.Candidate<Int>
        let list = [
            Candidate(id: 1, names: ["Café One", "FR: Café One"], isLocked: false),
            Candidate(id: 2, names: ["Sport"], isLocked: false),
            Candidate(id: 3, names: ["Sport", "Sport 2"], isLocked: true),
            Candidate(id: 4, names: ["Kids"], isLocked: true),
        ]
        XCTAssertEqual(TestModeLink.pick(" cafe one ", from: list), .one(1))
        XCTAssertEqual(TestModeLink.pick("fr: CAFE ONE", from: list), .one(1), "Two names of one candidate are one match")
        XCTAssertEqual(TestModeLink.pick("Café", from: list), .none, "Never a part of a name")
        XCTAssertEqual(TestModeLink.pick("Café One HD", from: list), .none)
        XCTAssertEqual(TestModeLink.pick("Sport", from: list), .many, "Matches are counted before the lock")
        XCTAssertEqual(TestModeLink.pick("Sport 2", from: list), .locked)
        XCTAssertEqual(TestModeLink.pick("Kids", from: list), .locked)
        XCTAssertEqual(TestModeLink.pick("  ", from: [Candidate(id: 1, names: [""], isLocked: false)]), .none)
    }

    func testProfileRule() {
        let pins = [false, true, false]
        XCTAssertEqual(TestModeRules.profile(1, pinProtected: pins), .index(0))
        XCTAssertEqual(TestModeRules.profile(2, pinProtected: pins), .refused(.pin))
        XCTAssertEqual(TestModeRules.profile(3, pinProtected: pins), .index(2))
        XCTAssertEqual(TestModeRules.profile(4, pinProtected: pins), .refused(.noMatch))
        XCTAssertEqual(TestModeRules.profile(0, pinProtected: pins), .refused(.noMatch))
    }

    func testScreenRule() {
        func refusal(
            inFront: Bool = true, settled: Bool = true, pin: Bool = false, blocked: Bool = false, covered: Bool = false
        ) -> TestModeResult? {
            TestModeRules.screenRefusal(
                inFront: inFront, settled: settled, pinEntryVisible: pin, linksBlocked: blocked, covered: covered
            )
        }
        XCTAssertNil(refusal())
        XCTAssertEqual(refusal(inFront: false), .gate)
        XCTAssertEqual(refusal(inFront: false, covered: true), .gate)
        XCTAssertEqual(refusal(settled: false), .gate)
        XCTAssertEqual(refusal(pin: true), .gate)
        XCTAssertEqual(refusal(blocked: true, covered: true), .gate)
        XCTAssertEqual(refusal(covered: true), .covered)
    }
}
