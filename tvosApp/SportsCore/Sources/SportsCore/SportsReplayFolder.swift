import Foundation

/// The kinds of fight replays, in the order of Android's list.
public enum FightCategory: Hashable, Sendable, CaseIterable {
    case ufc, ufcPPV, pflBellator, oneFC, oneFridayFights, bkfc, boxing, wwe

    /// The name of its folder, normalized, without the word "Replays".
    var folderKey: String {
        switch self {
        case .ufc: "ufc"
        case .ufcPPV: "ufc ppv"
        case .pflBellator: "pfl bellator"
        case .oneFC: "one fc"
        case .oneFridayFights: "one friday fights"
        case .bkfc: "bkfc"
        case .boxing: "boxing"
        case .wwe: "wwe"
        }
    }

    /// The categories with the replays of a league's cards.
    public static func categories(forLeagueKey key: String) -> [FightCategory] {
        switch key {
        case "mma/ufc": [.ufc, .ufcPPV]
        case "mma/pfl": [.pflBellator]
        default: []
        }
    }

    /// The categories on the page of a poster, in the order of the page.
    public static func categories(forPosterKey key: String) -> [FightCategory] {
        switch key {
        case "mma": [.ufc, .ufcPPV, .pflBellator, .oneFC, .oneFridayFights, .bkfc]
        case "boxing": [.boxing]
        case "wwe": [.wwe]
        default: []
        }
    }
}

/// A film folder of a provider, read from its name.
///
/// The name comes in three forms: `Replays · X · account`, `account · X`, and X alone.
public struct SportsReplayFolder: Hashable, Sendable {
    /// X, normalized, without the word "Replays".
    let key: String
    /// The account the folder comes from, as sent.
    let account: String?
    /// A folder that collects a month, a year or everything, told by the end of a name without an account.
    let isArchive: Bool
    private let normalizedName: String

    public init(name: String) {
        let parts = name.split(separator: "·").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let isReplays = parts.count >= 2 && parts[0].lowercased() == "replays"
        if isReplays {
            key = Self.key(parts[1])
            account = parts.count > 2 ? parts.dropFirst(2).joined(separator: " · ") : nil
        } else if parts.count == 2 {
            key = Self.key(parts[1])
            account = parts[0]
        } else {
            key = Self.key(name)
            account = nil
        }
        isArchive = account == nil && name.lowercased().contains(#/-\s*(?:monthly|yearly|all time)\s*$/#)
        normalizedName = name.sportsNormalized
    }

    private static func key(_ name: String) -> String {
        name.split(separator: " ").filter { $0.lowercased() != "replays" }.joined(separator: " ").sportsNormalized
    }
}

// MARK: - Fights

extension SportsReplayFolder {
    private static let mixedFightingKey = "fighting all time"
    private static let mixedWrestlingKey = "wrestling all time"

    /// What the folder can hold: its own category, or those of a mixed folder. Empty for a folder without fights.
    public var fightCategories: Set<FightCategory> {
        switch key {
        case Self.mixedFightingKey: Set(FightCategory.allCases).subtracting([.wwe])
        case Self.mixedWrestlingKey: [.wwe]
        default: Set(FightCategory.allCases.filter { $0.folderKey == key })
        }
    }

    public var isFightFolder: Bool {
        !fightCategories.isEmpty
    }

    /// The category of a replay in this folder. In the mixed fighting folder the title decides, and what it
    /// does not name is boxing. Nil in a folder without fights.
    public func fightCategory(ofTitle title: String) -> FightCategory? {
        guard key == Self.mixedFightingKey else { return fightCategories.first }
        let text = SportsReplayYear.removed(from: title).sportsNormalized
        if text.hasPrefix("ufc") { return .ufc }
        if text.hasPrefix("pfl") || text.hasPrefix("bellator") { return .pflBellator }
        if text.hasPrefix("one friday fights") { return .oneFridayFights }
        if text.sportsWords.first == "one" { return .oneFC }
        if text.hasPrefix("bkfc") { return .bkfc }
        return .boxing
    }
}

// MARK: - Games

extension SportsReplayFolder {
    /// Whether the name says replays at all.
    var isReplayFolder: Bool {
        normalizedName.contains("replay")
    }

    /// Whether the folder has replays of that league's games. Never for a league without a code.
    public func holdsGames(ofLeagueKey leagueKey: String) -> Bool {
        guard let code = SportsGameReplays.leagueCode(forLeagueKey: leagueKey) else { return false }
        return isReplayFolder && normalizedName.contains(code.sportsNormalized)
    }
}
