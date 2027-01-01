import Foundation

/// A fight card as ESPN's calendar lists it.
public struct FightCalendarEntry: Hashable, Sendable {
    public let leagueKey: String
    public let name: String
    /// The start of the main card.
    public let start: Date

    public init(leagueKey: String, name: String, start: Date) {
        self.leagueKey = leagueKey
        self.name = name
        self.start = start
    }

    /// The scoreboard days `yyyyMMdd` to ask for this card, one after the other until one has it.
    public var feedDays: [String] {
        [0, -24, 24].map { Self.feedDay(of: start.addingTimeInterval($0 * 3600)) }
    }

    /// ESPN files a card that starts at 01:00 UTC under the day before.
    static func feedDay(of start: Date) -> String {
        SportsDay(start.addingTimeInterval(-6 * 3600), in: .gmt).feedText
    }
}

/// What can stand for a fighter.
public enum FighterImage: Hashable, Sendable {
    case headshot, flag, glove
}

public struct Fighter: Hashable, Sendable {
    public let id: String
    public let name: String
    public let shortName: String?
    public let flagURL: String?

    public init(id: String, name: String, shortName: String? = nil, flagURL: String? = nil) {
        self.id = id
        self.name = name
        self.shortName = shortName
        self.flagURL = flagURL
    }

    /// ESPN does not have a picture of every fighter.
    public var headshotURL: String {
        "https://a.espncdn.com/i/headshots/mma/players/full/\(id).png"
    }

    /// The images to try, one after the other until one loads.
    public var images: [FighterImage] {
        flagURL == nil ? [.headshot, .glove] : [.headshot, .flag, .glove]
    }
}

/// One fight of a card.
///
/// `winnerID` gives the result away, so it is internal: outside this package it is not readable.
public struct FightBout: Hashable, Sendable {
    public let id: String
    public let weightClass: String?
    public let start: Date
    public let red: Fighter
    public let blue: Fighter

    var winnerID: String?

    public init(id: String, weightClass: String? = nil, start: Date, red: Fighter, blue: Fighter, winnerID: String? = nil) {
        self.id = id
        self.weightClass = weightClass
        self.start = start
        self.red = red
        self.blue = blue
        self.winnerID = winnerID
    }
}

public struct FightCard: Hashable, Sendable {
    public let leagueKey: String
    public let name: String
    /// The start of the main card.
    public let start: Date
    /// The start of the first bout.
    public let prelimsStart: Date?
    /// Earliest first.
    public let bouts: [FightBout]
    /// Networks as ESPN names them, in its order, each once.
    public let broadcasts: [String]

    public init(
        leagueKey: String,
        name: String,
        start: Date,
        prelimsStart: Date? = nil,
        bouts: [FightBout] = [],
        broadcasts: [String] = []
    ) {
        self.leagueKey = leagueKey
        self.name = name
        self.start = start
        self.prelimsStart = prelimsStart
        self.bouts = bouts
        self.broadcasts = broadcasts
    }

    /// The last bout of the card.
    public var mainEvent: FightBout? {
        bouts.last
    }
}

// MARK: - ESPN

extension ESPNSportsFeed {
    /// The cards that start at `since` or later, earliest first.
    public static func fightCalendar(from data: Data, leagueKey: String, since: Date) -> [FightCalendarEntry] {
        let league = SportsJSONObject(data: data).flatMap { SportsJSONObject($0.array("leagues")?.first) }
        return (league?.objects("calendar") ?? [])
            .compactMap { row in
                guard let start = date(from: row.text("startDate")), let name = row.text("label") else { return nil }
                return FightCalendarEntry(leagueKey: leagueKey, name: name, start: start)
            }
            .filter { $0.start >= since }
            .stablySorted { $0.start < $1.start }
    }

    /// The card called `name` in a scoreboard: the event of that name, else one that starts within 18 hours of
    /// `start`, else the only event there is. Nil without such an event or without a readable bout.
    ///
    /// `start` is the calendar's, the main card; the event's own date is that of the first bout.
    public static func fightCard(from data: Data, leagueKey: String, name: String, start: Date? = nil) -> FightCard? {
        let events = (SportsJSONObject(data: data)?.objects("events") ?? [])
            .filter { $0.array("competitions")?.isEmpty == false }
        let wanted = name.sportsNormalized
        let named = events.first { ($0.text("name") ?? "").sportsNormalized == wanted }
        let near = start.flatMap { start in
            events.first { event in
                date(from: event.text("date")).map { abs($0.milliseconds(since: start)) < 18 * 3_600_000 } ?? false
            }
        }
        guard let event = named ?? near ?? (events.count == 1 ? events.first : nil) else { return nil }

        let eventStart = date(from: event.text("date"))
        let competitions = event.objects("competitions")
        var boutIDs = Set<String>()
        let bouts = competitions
            .compactMap { bout($0, eventStart: eventStart) }
            .filter { boutIDs.insert($0.id).inserted }
        guard let firstBout = bouts.map(\.start).min() else { return nil }
        let first = eventStart ?? firstBout
        return FightCard(
            leagueKey: leagueKey,
            name: name,
            start: start ?? first,
            prelimsStart: first,
            bouts: bouts,
            broadcasts: fightBroadcasts(of: competitions)
        )
    }

    private static func bout(_ competition: SportsJSONObject, eventStart: Date?) -> FightBout? {
        let rows = competition.objects("competitors").stablySorted {
            ($0.int("order") ?? .max) < ($1.int("order") ?? .max)
        }
        let fighters = rows.compactMap { fighter($0) }
        guard fighters.count >= 2, let start = date(from: competition.text("date")) ?? eventStart else { return nil }
        return FightBout(
            id: competition.text("id") ?? "\(fighters[0].id)-\(fighters[1].id)",
            weightClass: competition.object("type")?.text("abbreviation"),
            start: start,
            red: fighters[0],
            blue: fighters[1],
            winnerID: rows.first { $0.bool("winner") == true }?.text("id")
        )
    }

    private static func fighter(_ row: SportsJSONObject) -> Fighter? {
        let athlete = row.object("athlete")
        guard let id = row.text("id"), let name = athlete?.text("displayName") ?? athlete?.text("fullName") else { return nil }
        return Fighter(id: id, name: name, shortName: athlete?.text("shortName"), flagURL: athlete?.object("flag")?.text("href"))
    }

    private static func fightBroadcasts(of competitions: [SportsJSONObject]) -> [String] {
        let listed = competitions.flatMap { $0.objects("broadcasts") }.flatMap { row in
            (row.array("names") ?? []).map { SportsJSONValue.text($0) } + [row.object("media")?.text("shortName")]
        }
        var seen = Set<String>()
        return listed.compactMap { $0 }.filter { seen.insert($0).inserted }
    }
}

// MARK: - TheSportsDB

/// The next events of the two fight sports ESPN has no feed of.
public enum TheSportsDBFeed {
    public enum League: Hashable, Sendable {
        case boxing, wrestling
    }

    public struct Event: Hashable, Sendable {
        public let title: String
        public let start: Date?
        /// False while only the day is known: `start` is then midnight UTC.
        public let isTimeKnown: Bool

        public init(title: String, start: Date?, isTimeKnown: Bool) {
            self.title = title
            self.start = start
            self.isTimeKnown = isTimeKnown
        }
    }

    /// With the key that is free for everyone. It refuses after about 15 requests in a row.
    public static func nextEventsURL(_ league: League) -> URL? {
        let id = switch league {
        case .boxing: "4445"
        case .wrestling: "4444"
        }
        return URL(string: "https://www.thesportsdb.com/api/v1/json/123/eventsnextleague.php?id=\(id)")
    }

    public static func events(from data: Data) -> [Event] {
        (SportsJSONObject(data: data)?.objects("events") ?? []).compactMap { row in
            guard let title = row.text("strEvent") else { return nil }
            // UTC, without a zone.
            let time = row.text("strTimestamp")
            let start = time.flatMap { ESPNSportsFeed.date(from: ($0.hasSuffix("Z") ? String($0.dropLast()) : $0) + "Z") }
            // An unknown time is sent as midnight without a local time.
            let isPlaceholder = time?.hasSuffix("T00:00:00") == true && row.text("strTimeLocal") == nil
            return Event(title: title, start: start, isTimeKnown: start != nil && !isPlaceholder)
        }
    }
}
