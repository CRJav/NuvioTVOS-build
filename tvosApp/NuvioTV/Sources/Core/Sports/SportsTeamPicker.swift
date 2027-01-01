import Foundation
import Observation
import SportsCore

/// The choice of teams for My Teams: the leagues, the teams of the chosen one and the search. What is followed is only in
/// `SportsData`. It lives as long as its window.
@MainActor @Observable
final class SportsTeamPicker {
    enum State: Equatable, Sendable {
        /// Also when the read was interrupted; `resume()` then reads again.
        case loading
        case failed
        case teams([SportsTeam])
    }

    let leagues = SportsLeague.all
    private(set) var league: SportsLeague
    private(set) var state = State.loading
    /// Stays when the league changes.
    var query = ""

    @ObservationIgnored private let data: SportsData
    @ObservationIgnored private var reading: Task<Void, Never>?

    init(data: SportsData) {
        self.data = data
        league = SportsLeague.all[0]
        read()
    }

    deinit { reading?.cancel() }

    /// The teams of the league that the search finds.
    var teams: [SportsTeam] {
        guard case .teams(let teams) = state else { return [] }
        return teams.filter { $0.matches(query: query) }
    }

    /// The chosen league again is only read when its teams are not there and not on their way.
    func choose(_ league: SportsLeague) {
        if league == self.league {
            if case .teams(let teams) = state, !teams.isEmpty { return }
            if reading != nil { return }
        }
        self.league = league
        read()
    }

    /// The app is in front again, or the player gone. A read that still seems to run was cancelled by that and only has not said
    /// so yet, so it is not waited for.
    func resume() {
        if state == .loading { read() }
    }

    func followedCount(in league: SportsLeague) -> Int {
        data.settings.followedTeams.filter { $0.leagueKey == league.key }.count
    }

    func isFollowing(_ team: SportsTeam) -> Bool { data.isFollowing(team) }

    func toggle(_ team: SportsTeam) { data.toggleFollow(team) }

    private func read() {
        reading?.cancel()
        state = .loading
        reading = Task { [weak self, data, league] in
            // `data` ends the read before with every new one: a task that is late must not end its successor's.
            guard !Task.isCancelled else { return }
            let read = await data.teams(ofLeague: league.key)
            guard !Task.isCancelled else { return }
            self?.land(read)
        }
    }

    private func land(_ read: SportsRead<[SportsTeam]>) {
        reading = nil
        if let teams = read.value {
            state = .teams(teams)
        } else if read.failed {
            state = .failed
        }
    }
}

extension SportsTeamPicker: Equatable {
    nonisolated static func == (lhs: SportsTeamPicker, rhs: SportsTeamPicker) -> Bool { lhs === rhs }
}
