import Foundation

/// The order of the providers as the viewer set it, and what it means for copies of the same replay.
public struct SportsReplayOrder: Hashable, Sendable {
    private let names: [String]
    private let normalizedNames: [String]

    /// The names in the viewer's order. A blank name fits nothing.
    public init(providerNames: [String]) {
        names = providerNames
        normalizedNames = providerNames.map(\.sportsNormalized)
    }

    /// The rank of everything in a folder. One provider can pass on the folders of several accounts, so the
    /// account in the folder's name counts before the name of the provider it came from.
    public func rank(ofFolder folderName: String, provider: String? = nil) -> SportsReplayRank {
        let folder = SportsReplayFolder(name: folderName)
        let providerIndex = index(in: provider)
        return SportsReplayRank(
            source: index(in: folder.account) ?? providerIndex ?? names.count,
            provider: providerIndex ?? names.count,
            isArchive: folder.isArchive
        )
    }

    /// `providers` in the viewer's order; unknown ones last, in the order given.
    public func sorted<Provider>(_ providers: [Provider], name: (Provider) -> String) -> [Provider] {
        providers.map { (provider: $0, index: index(in: name($0)) ?? names.count) }
            .stablySorted { $0.index < $1.index }
            .map(\.provider)
    }

    /// Where a folder comes from, in short: the viewer's own name for the account in the folder's name, else the
    /// account as sent. Nil when the name has none.
    public func sourceLabel(ofFolder folderName: String) -> String? {
        let account = SportsReplayFolder(name: folderName).account
        return index(in: account).map { names[$0] } ?? account
    }

    /// The name that stands in `text` as whole words; the longest one when several do, then the first.
    private func index(in text: String?) -> Int? {
        guard let text = text?.sportsNormalized else { return nil }
        let fitting = normalizedNames.indices.filter { text.containsSportsWords(normalizedNames[$0]) }
        return fitting.stablySorted { normalizedNames[$0].count > normalizedNames[$1].count }.first
    }
}

/// How good a copy is; the smallest rank is the best.
public struct SportsReplayRank: Hashable, Comparable, Sendable {
    /// The place of the account or provider the copy comes from.
    let source: Int
    /// The place of the provider that passes it on.
    let provider: Int
    let isArchive: Bool

    /// Whether both come from the same account or provider, so that their folders are looked through together.
    public func hasSameSource(as other: SportsReplayRank) -> Bool {
        source == other.source
    }

    public static func < (lhs: SportsReplayRank, rhs: SportsReplayRank) -> Bool {
        (lhs.source, lhs.provider, lhs.isArchive ? 1 : 0) < (rhs.source, rhs.provider, rhs.isArchive ? 1 : 0)
    }
}
