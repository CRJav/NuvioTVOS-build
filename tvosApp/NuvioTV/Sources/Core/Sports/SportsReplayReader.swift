import Foundation
import SportsCore

/// A provider as the search for replays sees it.
struct SportsReplayProvider: Sendable {
    /// `none`: a provider without film folders, which has no "Replays" button.
    enum Replays: Sendable { case on, off, none }

    let id: UUID
    let name: String
    /// Only to tell which providers lead to the same server.
    let server: URL?
    let replays: Replays
}

/// A film folder of a provider that is worth asking.
struct SportsReplaySourceFolder: Hashable, Sendable {
    let providerID: UUID
    let folderID: String
    let folderName: String
    let rank: SportsReplayRank
}

struct SportsReplayFilm: Hashable, Sendable {
    let streamID: String
    let title: String
    let containerExtension: String?
    let added: Date?
}

/// What is needed to play a replay. Without the provider's title, which can give the score away.
struct SportsReplay: Hashable, Sendable {
    let sourceID: UUID
    let streamID: String
    let containerExtension: String?

    /// Names it in `SportsReplayPlaces`.
    var placeKey: String { "\(sourceID.uuidString)/\(streamID)" }
}

/// Thrown by `SportsReplayReader.listFilms` for a folder over the client's limit.
struct SportsReplayFolderTooLarge: Error {}

/// Looks for replays in the film folders of the providers. The folder lists are read side by side, the folders one at a time;
/// nothing is kept between two searches.
/// Every call throws `CancellationError` once its task is cancelled, and nothing else: what can't be read counts as empty.
struct SportsReplayReader: Sendable {
    /// Every provider that is turned on, in the viewer's order, also those that are not asked: their names count.
    let providers: [SportsReplayProvider]
    let listFolders: @Sendable (_ providerID: UUID) async throws -> [(id: String, name: String)]
    let listFilms: @Sendable (_ providerID: UUID, _ folderID: String) async throws -> [SportsReplayFilm]
    let log: @Sendable (String) -> Void

    var order: SportsReplayOrder { SportsReplayOrder(providerNames: providers.map(\.name)) }
}

// MARK: - Folders and their films

extension SportsReplayReader {
    /// The folders `isWanted` picks, each once, the best first.
    func folders(where isWanted: (SportsReplayFolder) -> Bool) async throws -> [SportsReplaySourceFolder] {
        try Task.checkCancellation()
        let asked = providers.filter { $0.replays == .on }
        // Small, and each from another provider: one that is slow or down must not hold up the rest.
        let answers = await withTaskGroup(of: (Int, [FolderKey]?).self) { [listFolders] group in
            for (index, provider) in asked.enumerated() {
                group.addTask {
                    (index, try? await listFolders(provider.id).map { FolderKey(id: $0.id, name: $0.name) })
                }
            }
            return await group.reduce(into: [Int: [FolderKey]]()) { $0[$1.0] = $1.1 }
        }
        try Task.checkCancellation()
        // In the viewer's order again, whichever came first.
        let lists = asked.enumerated().compactMap { index, provider in
            answers[index].map { (provider: provider, folders: $0) }
        }

        let servers = Self.servers(lists.map { (Self.address($0.provider.server), Set($0.folders)) })
        let order = order
        let isOff = offRule(order)
        var seen: [Int: Set<FolderKey>] = [:]
        var found: [SportsReplaySourceFolder] = []
        for (list, server) in zip(lists, servers) {
            for folder in list.folders where isWanted(SportsReplayFolder(name: folder.name)) && !isOff(folder.name) {
                guard seen[server, default: []].insert(folder).inserted else { continue }
                found.append(SportsReplaySourceFolder(
                    providerID: list.provider.id, folderID: folder.id, folderName: folder.name,
                    rank: order.rank(ofFolder: folder.name, provider: list.provider.name)
                ))
            }
        }
        return found.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element)
    }

    /// Sorted folders cut where the source changes. A source is searched whole before the next one is asked.
    static func steps(_ folders: [SportsReplaySourceFolder]) -> [[SportsReplaySourceFolder]] {
        var steps: [[SportsReplaySourceFolder]] = []
        for folder in folders {
            if let last = steps.last?.last, last.rank.hasSameSource(as: folder.rank) {
                steps[steps.count - 1].append(folder)
            } else {
                steps.append([folder])
            }
        }
        return steps
    }

    /// `leagueKey` is for the log, which must not get the folder's name: it holds a provider's.
    func films(in folder: SportsReplaySourceFolder, leagueKey: String) async throws -> [SportsReplayFilm] {
        try Task.checkCancellation()
        var films: [SportsReplayFilm] = []
        do {
            films = try await listFilms(folder.providerID, folder.folderID)
        } catch is SportsReplayFolderTooLarge {
            log("replay folder over the limit, skipped: id=\(folder.folderID) league=\(leagueKey)")
        } catch {}
        try Task.checkCancellation()
        return films
    }

    private struct FolderKey: Hashable {
        let id: String
        let name: String
    }

    /// Whether a folder's label names a provider that is off and no other provider of that name is on. Goes by the rank, so that
    /// a label fits a name here exactly when it does in the order.
    private func offRule(_ order: SportsReplayOrder) -> (String) -> Bool {
        let nameless = order.rank(ofFolder: "")
        let named = providers.map { (replays: $0.replays, rank: order.rank(ofFolder: "", provider: $0.name)) }
            .filter { !$0.rank.hasSameSource(as: nameless) }
        return { folderName in
            let label = order.rank(ofFolder: folderName)
            let fitting = named.filter { $0.rank.hasSameSource(as: label) }.map(\.replays)
            return fitting.contains(.off) && !fitting.contains(.on)
        }
    }

    /// Host, port and path. Scheme and login don't count: both can differ on the way to one server.
    private static func address(_ url: URL?) -> String? {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let port = parts.port ?? (parts.scheme?.lowercased() == "https" ? 443 : 80)
        return "\(host):\(port)/" + parts.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// A number per list, equal for those of one server: the same address, or the same folders, as one server can have several
    /// addresses (at home and from outside).
    private static func servers(_ lists: [(address: String?, folders: Set<FolderKey>)]) -> [Int] {
        var servers = Array(lists.indices)
        for (index, list) in lists.enumerated() {
            for (earlier, other) in lists[..<index].enumerated() {
                let isSame = (list.address != nil && list.address == other.address)
                    || (!list.folders.isEmpty && list.folders == other.folders)
                guard isSame, servers[index] != servers[earlier] else { continue }
                // Everything already joined to either moves along.
                let (old, new) = (servers[index], servers[earlier])
                servers = servers.map { $0 == old ? new : $0 }
            }
        }
        return servers
    }
}

// MARK: - Games

extension SportsReplayReader {
    /// The replay of a finished game: the best one of the first source that has any.
    func replay(of game: SportsGame) async throws -> SportsReplay? {
        // Others have no replays, so nobody needs to be asked.
        guard SportsGameReplays.leagueCode(forLeagueKey: game.leagueKey) != nil, game.competitors.count == 2 else { return nil }
        for step in Self.steps(try await folders { $0.holdsGames(ofLeagueKey: game.leagueKey) }) {
            var candidates: [SportsGameReplays.Candidate<SportsReplay>] = []
            for folder in step {
                candidates += try await films(in: folder, leagueKey: game.leagueKey).map { film in
                    SportsGameReplays.Candidate(
                        id: SportsReplay(
                            sourceID: folder.providerID, streamID: film.streamID, containerExtension: film.containerExtension
                        ),
                        title: film.title, folderName: folder.folderName, rank: folder.rank
                    )
                }
            }
            if let best = SportsGameReplays.best(for: game, among: candidates) { return best.id }
        }
        return nil
    }
}

// MARK: - Fights

/// How a fight replay is found again: what plays it, and where it comes from.
struct SportsFightFilm: Hashable, Sendable {
    let replay: SportsReplay
    /// The account in the folder's name, else the provider's name.
    let sourceLabel: String
}

typealias SportsFightReplay = FightReplay<SportsFightFilm>

extension SportsReplayReader {
    /// The replays of these categories, from the folders of every provider: unlike for a game, a source with a hit does not end
    /// the search, as each has other fights.
    func fightReplays(_ categories: [FightCategory]) async throws -> [SportsFightReplay] {
        guard !categories.isEmpty else { return [] }
        let order = order
        var found: [SportsFightReplay] = []
        for folder in try await folders(where: { !$0.fightCategories.isDisjoint(with: categories) }) {
            let provider = providers.first { $0.id == folder.providerID }?.name ?? ""
            let label = order.sourceLabel(ofFolder: folder.folderName) ?? provider
            found += try await films(in: folder, leagueKey: "fights").compactMap { film in
                FightReplay(
                    id: SportsFightFilm(
                        replay: SportsReplay(
                            sourceID: folder.providerID, streamID: film.streamID, containerExtension: film.containerExtension
                        ),
                        sourceLabel: label
                    ),
                    title: film.title, added: film.added, folderName: folder.folderName, providerName: provider, order: order
                )
            }
        }
        return FightReplay.list(found, categories: categories)
    }
}
