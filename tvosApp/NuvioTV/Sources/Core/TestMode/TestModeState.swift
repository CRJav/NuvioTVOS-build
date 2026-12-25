import Foundation

/// A focused control's fixed name. Only literals and a position can enter, so no runtime text ever reaches the line.
struct TestModeFocus: Equatable, Sendable {
    let word: String

    /// `index`: the 1-based position in a list, written as `.N`.
    init(_ name: StaticString, _ index: Int? = nil) {
        word = index.map { "\(name).\($0)" } ?? "\(name)"
    }
}

/// The state line of the TV check (docs/reviews/test-mode-plan.md, section 3): a fixed list of fields, never free text.
struct TestModeState: Equatable, Sendable {
    enum Screen: String, CaseIterable, Sendable {
        case login, profiles, loading, home, live, library, settings, search, calendar, party, surprise, shows, movies
        case collection, details, player, multiview, cloud, person, production
        case other
    }

    enum Player: String, CaseIterable, Sendable {
        case none, idle, buffering, playing, paused, error, ended
    }

    struct Link: Equatable, Sendable {
        /// nil: a link of no known kind.
        let kind: TestModeLink.Kind?
        let result: TestModeResult
    }

    /// The key window's focused item: its class, and whether it has a label and an identifier (never their text).
    struct Probe: Equatable, Sendable {
        let className: String
        let hasLabel: Bool
        let hasID: Bool

        init(className: String, hasLabel: Bool, hasID: Bool) {
            let name = className.prefix { $0 != "<" }
            let isPlain = !name.isEmpty && name.count <= 64 && name.unicodeScalars.allSatisfy {
                ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_"
            }
            self.className = isPlain ? String(name) : "other"
            self.hasLabel = hasLabel
            self.hasID = hasID
        }
    }

    var seq = 0
    var screen: Screen = .other
    var focus: TestModeFocus?
    var player: Player = .none
    var position: Double?
    var length: Double?
    var tiles = 0
    var memoryMB: Double?
    var availableMB: Double?
    var avioMB: Int?
    /// 2.4 T110: the override is on, so a jump of "Catch up after tune-in" is no proof of Dolby.
    var asDolby = false
    var link: Link?
    var probe: Probe?

    var line: String {
        [
            "v=1",
            "seq=\(seq)",
            "screen=\(screen.rawValue)",
            "focus=\(focus?.word ?? "other")",
            "player=\(player.rawValue)",
            "pos=\(Self.number(position))",
            "len=\(Self.number(length))",
            "tiles=\(tiles)",
            "memMB=\(Self.number(memoryMB))",
            "availMB=\(Self.number(availableMB))",
            "avioMB=\(avioMB.map(String.init) ?? "-")",
            "asDolby=\(asDolby ? "on" : "off")",
            "link=\(link.map { "\($0.kind?.rawValue ?? "-"):\($0.result.rawValue)" } ?? "-")",
            "probe=\(probe.map { "\($0.className),label:\($0.hasLabel ? "y" : "n"),id:\($0.hasID ? "y" : "n")" } ?? "none")",
        ].joined(separator: " ")
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite, abs(value) < 1_000_000_000 else { return "-" }
        return String(Int(value))
    }
}
