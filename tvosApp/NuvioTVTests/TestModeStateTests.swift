import XCTest
@testable import NuvioTV

/// 2.4 T99: Test Mode's state line: a fixed list of fields that no private text can enter.
final class TestModeStateTests: XCTestCase {
    func testExactLine() {
        var state = TestModeState()
        state.seq = 41
        state.screen = .player
        state.focus = TestModeFocus("player.action.captions")
        state.player = .playing
        state.position = 63.9
        state.length = 3600
        state.memoryMB = 536.4
        state.availableMB = 1561
        state.avioMB = 1011
        state.link = .init(kind: .play, result: .ok)
        state.probe = .init(className: "UIKitFocusableViewResponderItem", hasLabel: false, hasID: false)
        XCTAssertEqual(
            state.line,
            "v=1 seq=41 screen=player focus=player.action.captions player=playing pos=63 len=3600 tiles=0 memMB=536 "
                + "availMB=1561 avioMB=1011 asDolby=off link=play:ok probe=UIKitFocusableViewResponderItem,label:n,id:n"
        )
    }

    func testEmptyLine() {
        XCTAssertEqual(
            TestModeState().line,
            "v=1 seq=0 screen=other focus=other player=none pos=- len=- tiles=0 memMB=- availMB=- avioMB=- asDolby=off link=- probe=none"
        )
    }

    func testTheOverrideShows() {
        var state = TestModeState()
        state.asDolby = true
        XCTAssertTrue(state.line.contains(" asDolby=on "))
    }

    func testNumbersThatAreNone() {
        var state = TestModeState()
        for value in [Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            state.position = value
            state.memoryMB = value
            XCTAssertTrue(state.line.contains(" pos=- "))
            XCTAssertTrue(state.line.contains(" memMB=- "))
        }
    }

    func testFocusPositionAndLinkWords() {
        XCTAssertEqual(TestModeFocus("guide.row", 3).word, "guide.row.3")
        var state = TestModeState()
        state.link = .init(kind: nil, result: .unknown)
        XCTAssertTrue(state.line.contains(" link=-:unknown "))
        state.link = .init(kind: .live, result: .manyMatches)
        XCTAssertTrue(state.line.contains(" link=live:many-matches "))
    }

    func testProbeKeepsOnlyAPlainClassName() {
        func name(_ text: String) -> String {
            TestModeState.Probe(className: text, hasLabel: true, hasID: false).className
        }
        XCTAssertEqual(name("UIButton"), "UIButton")
        XCTAssertEqual(name("PlatformViewHost<ModifiedContent<Text, String>>"), "PlatformViewHost")
        XCTAssertEqual(name("_TtC7Nuvio_4Item"), "_TtC7Nuvio_4Item")
        for text in ["", "<Text>", "A B", "a\nb", "a=b", "naïve", "http://192.168.1.100", String(repeating: "a", count: 65)] {
            XCTAssertEqual(name(text), "other", text)
        }
    }

    /// A login, an address and a token as a class, a channel and a folder: none of it comes out.
    func testNoPrivateTextComesOut() throws {
        let secrets = ["user@example.com", "http://192.168.1.100:9191/live/name/word", "token-1234 abc"]
        for secret in secrets {
            let encoded = try XCTUnwrap(secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
            for text in ["nuvio://test/play?channel=\(encoded)", "nuvio://test/live?folder=\(encoded)"] {
                guard case .go(let link) = TestModeLink.route(try XCTUnwrap(URL(string: text)), isOn: true) else {
                    return XCTFail(text)
                }
                var state = TestModeState()
                state.link = .init(kind: link.kind, result: .noMatch)
                state.probe = .init(className: secret, hasLabel: true, hasID: true)
                XCTAssertEqual(
                    state.line,
                    "v=1 seq=0 screen=other focus=other player=none pos=- len=- tiles=0 memMB=- availMB=- avioMB=- asDolby=off "
                        + "link=\(link.kind.rawValue):no-match probe=other,label:y,id:y"
                )
            }
        }
    }
}
