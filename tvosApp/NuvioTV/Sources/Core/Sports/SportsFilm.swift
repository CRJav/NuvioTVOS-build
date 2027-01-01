import Foundation

/// What was found for a finished game, ready for the player. `title` is the caller's own: what a provider or the recording
/// server calls it can give the score away.
struct SportsFilm: Equatable, Sendable {
    private static let replayPrefix = "sports:replay:"

    let metaID: String
    let title: String
    let url: URL
    let headers: [String: String]
    /// Seconds.
    let resumeFrom: Double?

    private init(metaID: String, title: String, url: URL, headers: [String: String], resumeFrom: Double? = nil) {
        self.metaID = metaID
        self.title = title
        self.url = url
        self.headers = headers
        self.resumeFrom = resumeFrom
    }

    /// The id is the one of the Recordings page.
    static func recording(_ recording: SportsRecording, title: String, url: URL, headers: [String: String]) -> SportsFilm {
        SportsFilm(metaID: "dvr:recording:\(recording.id)", title: title, url: url, headers: headers)
    }

    /// Goes on where the profile left it.
    static func replay(
        _ replay: SportsReplay, title: String, url: URL, headers: [String: String], places: SportsReplayPlaces?
    ) -> SportsFilm {
        SportsFilm(
            metaID: replayPrefix + replay.placeKey, title: title, url: url, headers: headers,
            resumeFrom: places?.place(for: replay.placeKey)?.position
        )
    }

    static func playFromStart(_ found: SportsPlayFromStart, title: String, url: URL, headers: [String: String]) -> SportsFilm {
        SportsFilm(
            metaID: "catchup:sports:\(found.channel.id):\(Int(found.start.timeIntervalSince1970))", title: title, url: url,
            headers: headers
        )
    }

    /// `SportsReplay.placeKey` of a replay's id; nil for every other film.
    static func placeKey(ofMetaID metaID: String?) -> String? {
        guard let metaID, metaID.hasPrefix(replayPrefix), metaID.count > replayPrefix.count else { return nil }
        return String(metaID.dropFirst(replayPrefix.count))
    }
}
