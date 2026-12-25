import Foundation

/// The TV check's links (`nuvio://test/<kind>`, docs/reviews/test-mode-plan.md): a fixed list that only opens places.
/// Pure: parsing, name matching and the refusal rules; `TestModeCenter` holds the state, the screens do the opening.
enum TestModeLink: Equatable, Sendable {
    /// 1-based position in the profile list.
    case profile(Int)
    case live(folder: String)
    case play(channel: String)
    case multiview(channel: String)
    case recordings
    case diagnostics

    /// The state line's fixed words.
    enum Kind: String, CaseIterable, Sendable {
        case profile, live, play, multiview, recordings, diagnostics
    }

    var kind: Kind {
        switch self {
        case .profile: return .profile
        case .live: return .live
        case .play: return .play
        case .multiview: return .multiview
        case .recordings: return .recordings
        case .diagnostics: return .diagnostics
        }
    }

    enum Route: Equatable {
        /// Any other link: the app's own handling.
        case notTest
        /// A test link with the mode off.
        case dropped
        case refused(Kind?, TestModeResult)
        case go(TestModeLink)
    }

    private static let schemes: Set<String> = ["nuvio", "nuvio-tv", "com.nuvio.app.tv"]
    private static let canonicalSchemes: Set<String> = ["nuvio", "nuvio-tv"]

    /// Read from the raw text, not `URL.host`/`URL.path`, whose answers for `nuvio:test/x` differ between systems: every
    /// spelling the app's own link handling could read as "test" must be caught here.
    static func route(_ url: URL, isOn: Bool) -> Route {
        let raw = url.absoluteString
        guard let colon = raw.firstIndex(of: ":") else { return .notTest }
        let scheme = raw[..<colon].lowercased()
        guard schemes.contains(scheme) else { return .notTest }
        let rest = raw[raw.index(after: colon)...]
        let beforeFragment = rest.prefix { $0 != "#" }
        let hasFragment = beforeFragment.endIndex != rest.endIndex
        let address = beforeFragment.prefix { $0 != "?" }
        let hasQuery = address.endIndex != beforeFragment.endIndex

        var authority: Substring?
        var path = address
        if address.hasPrefix("//") {
            let afterSlashes = address.dropFirst(2)
            let found = afterSlashes.prefix { $0 != "/" }
            authority = found
            path = afterSlashes[found.endIndex...]
        }
        let host = plain((authority ?? "").split(separator: "@", omittingEmptySubsequences: false).last?.prefix { $0 != ":" } ?? "")
        let firstPart = plain(path.split(separator: "/").first ?? "")
        guard host == "test" || (host.isEmpty && firstPart == "test") else { return .notTest }
        guard isOn else { return .dropped }

        guard canonicalSchemes.contains(scheme), authority?.lowercased() == "test",
              path.hasPrefix("/"), let kind = Kind(rawValue: String(path.dropFirst())) else {
            return .refused(nil, .unknown)
        }
        guard !hasFragment, let link = parse(kind, url: raw, hasQuery: hasQuery) else {
            return .refused(kind, .badParameter)
        }
        return .go(link)
    }

    private static func plain(_ text: Substring) -> String {
        (String(text).removingPercentEncoding ?? String(text)).lowercased()
    }

    /// The link with exactly its own parameter, once and not empty; nil otherwise.
    private static func parse(_ kind: Kind, url: String, hasQuery: Bool) -> TestModeLink? {
        func value(_ name: String) -> String? {
            guard let items = URLComponents(string: url)?.queryItems, items.count == 1,
                  items[0].name == name, let value = items[0].value,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        switch kind {
        case .profile:
            guard let text = value("n"), let number = Int(text), number >= 1, String(number) == text else { return nil }
            return .profile(number)
        case .live:
            return value("folder").map { .live(folder: $0) }
        case .play:
            return value("channel").map { .play(channel: $0) }
        case .multiview:
            return value("channel").map { .multiview(channel: $0) }
        case .recordings:
            return hasQuery ? nil : .recordings
        case .diagnostics:
            return hasQuery ? nil : .diagnostics
        }
    }

    // MARK: - Names

    struct Candidate<ID: Equatable> {
        let id: ID
        let names: [String]
        let isLocked: Bool
    }

    enum Pick<ID: Equatable>: Equatable {
        case one(ID)
        case locked
        case none
        case many
    }

    /// The one candidate with this name: the whole name, without regard to case, accents or outer spaces, never a part
    /// of it. Matches are counted before the lock, so a locked one is never told apart from its namesake.
    static func pick<ID: Equatable>(_ name: String, from candidates: [Candidate<ID>]) -> Pick<ID> {
        let wanted = folded(name)
        guard !wanted.isEmpty else { return .none }
        var match: Candidate<ID>?
        for candidate in candidates where candidate.names.contains(where: { folded($0) == wanted }) {
            guard match == nil else { return .many }
            match = candidate
        }
        guard let match else { return .none }
        return match.isLocked ? .locked : .one(match.id)
    }

    private static func folded(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

/// A link's result, the state line's fixed words.
enum TestModeResult: String, CaseIterable, Sendable {
    case ok, pending, unknown
    case badParameter = "bad-parameter"
    case gate, pin, locked
    case noMatch = "no-match"
    case manyMatches = "many-matches"
    case noLiveTV = "no-live-tv"
    case covered, failed, timeout, replaced
}

/// Which links are refused before anything on screen changes.
enum TestModeRules {
    /// The app is not in front, or sign-in, profile choice or a PIN is up (`gate`), or something the link must not
    /// close is (`covered`).
    static func screenRefusal(
        inFront: Bool, settled: Bool, pinEntryVisible: Bool, linksBlocked: Bool, covered: Bool
    ) -> TestModeResult? {
        guard inFront, settled, !pinEntryVisible, !linksBlocked else { return .gate }
        return covered ? .covered : nil
    }

    enum ProfileTarget: Equatable {
        case index(Int)
        case refused(TestModeResult)
    }

    /// The nth profile (1-based); one with a PIN is always refused.
    static func profile(_ number: Int, pinProtected: [Bool]) -> ProfileTarget {
        guard number >= 1, number <= pinProtected.count else { return .refused(.noMatch) }
        return pinProtected[number - 1] ? .refused(.pin) : .index(number - 1)
    }
}
