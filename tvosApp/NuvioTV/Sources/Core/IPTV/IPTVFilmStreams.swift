import Foundation

/// What the server says about a film (`get_vod_info`). Any field can be missing without the others.
struct IPTVFilmDetails: Equatable, Sendable {
    var height: Int?
    var videoCodec: String?
    var audioCodec: String?
    /// The number of channels as sent, such as "6".
    var audioChannels: String?
    var durationSeconds: Int?
    var bitrateKbps: Int?
}

/// What was seen while a copy played, in the words of the line. Kept by `IPTVFilmQualityStore`.
struct IPTVFilmMeasuredQuality: Equatable, Codable, Sendable {
    var width: Int?
    var height: Int?
    var videoCodec: String?
    var hdr: String?
    var audioCodec: String?
    var audioChannels: Int?

    private enum CodingKeys: String, CodingKey {
        case width = "w", height = "h", videoCodec = "v", hdr = "r", audioCodec = "a", audioChannels = "c"
    }
}

extension IPTVFilmDetails {
    /// Reads strings and numbers alike; a part that is missing or not an object leaves its fields empty.
    static func parse(_ data: Data) throws -> IPTVFilmDetails {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw IPTVXtreamError.invalidResponse
        }
        let info = root["info"] as? [String: Any]
        let video = info?["video"] as? [String: Any]
        let audio = info?["audio"] as? [String: Any]
        return IPTVFilmDetails(
            height: number(video?["height"]),
            videoCodec: text(video?["codec_name"]),
            audioCodec: text(audio?["codec_name"]),
            audioChannels: text(audio?["channels"]),
            durationSeconds: number(info?["duration_secs"]) ?? text(info?["duration"]).flatMap(seconds),
            bitrateKbps: number(info?["bitrate"])
        )
    }

    private static func text(_ value: Any?) -> String? {
        if let string = value as? String { return IPTVFilmText.trimmed(string) }
        return (value as? NSNumber)?.stringValue
    }

    private static func number(_ value: Any?) -> Int? { text(value).flatMap { Int($0) } }

    /// "HH:MM:SS", "MM:SS" or "SS".
    private static func seconds(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0
        for part in parts {
            // The upper limit keeps a senseless answer from overflowing.
            guard let part, (0...1_000_000).contains(part) else { return nil }
            total = total * 60 + part
        }
        return total
    }
}

/// The description line of a film's source, as on Android.
enum IPTVFilmLine {
    /// For a film without copies: "MKV · 1080p · HEVC · EAC3 5.1 · 1h 30m · 8.5 Mbps", as much of it as is known.
    static func quality(containerExtension: String, details: IPTVFilmDetails?) -> String {
        joined([containerExtension.uppercased()] + parts(details))
    }

    /// For one copy: "4K (provider) · <category> · MKV". A measured quality takes the place of "4K (provider)".
    /// `details` only for the server's own copy: they describe no other.
    static func copy(_ copy: IPTVFilmCopy, details: IPTVFilmDetails?, measured: IPTVFilmMeasuredQuality?) -> String {
        var line: [String] = []
        if let measured {
            let label = measuredLabel(measured)
            if !label.isEmpty { line.append(label) }
        } else if IPTVFilmCopies.looksLike4K(category: copy.category) {
            line.append("4K (provider)")
        }
        if !IPTVFilmText.trimmed(copy.category).isEmpty { line.append(copy.category) }
        line.append(copy.containerExtension.uppercased())
        return joined(line + parts(details))
    }

    /// "4K measured · HEVC · E-AC-3 5.1"; empty when nothing is known.
    static func measuredLabel(_ measured: IPTVFilmMeasuredQuality) -> String {
        let audio = [measured.audioCodec, channels(measured.audioChannels.map { String($0) })].compactMap { $0 }
        return joined([
            resolution(measured.height).map { "\($0) measured" }, measured.videoCodec, measured.hdr, spaced(audio)
        ].compactMap { $0 })
    }

    static func resolution(_ height: Int?) -> String? {
        guard let height, height > 0 else { return nil }
        if height >= 2_000 { return "4K" }
        if height >= 1_000 { return "1080p" }
        return height >= 700 ? "720p" : "SD"
    }

    /// An unknown codec is shown as it is, in capitals.
    static func videoCodec(_ name: String?) -> String? {
        guard let codec = lowercased(name) else { return nil }
        if codec.contains("hevc") || codec.contains("265") { return "HEVC" }
        if codec.contains("avc") || codec.contains("264") { return "H.264" }
        if codec.contains("av1") { return "AV1" }
        return codec.contains("vp9") ? "VP9" : codec.uppercased()
    }

    /// From the player's own label, such as "Dolby Vision P8.1" or "HDR10/PQ"; nil for SDR.
    static func hdr(_ label: String?) -> String? {
        guard let label = lowercased(label) else { return nil }
        let known = [("dolby vision", "Dolby Vision"), ("hdr10+", "HDR10+"), ("hdr10", "HDR10"), ("hlg", "HLG")]
        return known.first { label.contains($0.0) }?.1
    }

    static func audioCodec(_ name: String?) -> String? {
        guard let codec = lowercased(name) else { return nil }
        if codec == "ac3" { return "AC3" }
        let known = [
            ("truehd", "TrueHD"), ("eac3", "EAC3"), ("dts", "DTS"), ("aac", "AAC"), ("flac", "FLAC"), ("opus", "Opus"), ("mp3", "MP3")
        ]
        return known.first { codec.contains($0.0) }?.1 ?? codec.uppercased()
    }

    static func channels(_ count: String?) -> String? {
        guard let count = count.flatMap({ Int(IPTVFilmText.trimmed($0)) }), count > 0 else { return nil }
        return [1: "1.0", 2: "2.0", 6: "5.1", 7: "6.1", 8: "7.1"][count] ?? "\(count)ch"
    }

    static func runtime(_ seconds: Int?) -> String? {
        guard let seconds, seconds >= 60 else { return nil }
        let hours = seconds / 3_600, minutes = seconds % 3_600 / 60
        return [hours > 0 ? "\(hours)h" : nil, minutes > 0 ? "\(minutes)m" : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// Whole numbers only, so that the half rounds up as on Android and the point is always ".".
    static func bitrate(_ kbps: Int?) -> String? {
        guard let kbps, kbps > 0 else { return nil }
        guard kbps >= 1_000 else { return "\(kbps) Kbps" }
        let tenths = kbps / 100 + (kbps % 100 >= 50 ? 1 : 0)
        return "\(tenths / 10).\(tenths % 10) Mbps"
    }

    private static func parts(_ details: IPTVFilmDetails?) -> [String] {
        guard let details else { return [] }
        return [
            resolution(details.height),
            videoCodec(details.videoCodec),
            spaced([audioCodec(details.audioCodec), channels(details.audioChannels)].compactMap { $0 }),
            runtime(details.durationSeconds),
            bitrate(details.bitrateKbps)
        ].compactMap { $0 }
    }

    private static func joined(_ parts: [String]) -> String { parts.joined(separator: " · ") }

    private static func spaced(_ parts: [String]) -> String? {
        let text = parts.joined(separator: " ")
        return IPTVFilmText.trimmed(text).isEmpty ? nil : text
    }

    private static func lowercased(_ name: String?) -> String? {
        let text = IPTVFilmText.trimmed(name ?? "").lowercased()
        return text.isEmpty ? nil : text
    }
}

/// The film a source list is for.
struct IPTVFilmPage: Equatable, Sendable {
    let contentID: String
    let title: String?
    let year: Int?
    let tmdbID: Int?
    let profileID: String
    /// Set for a page of the provider's own list ("iptv-vod:<source>:movie:<id>"): only that film of that provider.
    let ownFilm: OwnFilm?

    struct OwnFilm: Equatable, Sendable {
        let sourceID: UUID
        let streamID: String
    }

    /// Nil for anything but a film, and for a film without a title and a TMDB id, which match nothing.
    init?(contentID: String, type: String, title: String?, year: Int?, tmdbID: Int?, profileID: String?) {
        guard let profileID, !profileID.isEmpty else { return nil }
        self.contentID = contentID
        self.title = title
        self.year = year
        self.profileID = profileID
        if IPTVVODItem.isPortalVODContentID(contentID) {
            let parts = contentID.dropFirst(IPTVVODItem.contentIDPrefix.count).split(separator: ":", maxSplits: 2).map(String.init)
            guard parts.count == 3, parts[1] == IPTVVODKind.movie.rawValue, let sourceID = UUID(uuidString: parts[0]) else { return nil }
            ownFilm = OwnFilm(sourceID: sourceID, streamID: parts[2])
            self.tmdbID = tmdbID
            return
        }
        guard !NuvioMeta.isSeriesType(type) else { return nil }
        ownFilm = nil
        let given = tmdbID.flatMap { $0 > 0 ? $0 : nil }
        let id = given ?? (contentID.lowercased().hasPrefix("tmdb:") ? Int(contentID.dropFirst(5)) : nil)
        guard id != nil || !IPTVFilmText.trimmed(title ?? "").isEmpty else { return nil }
        self.tmdbID = id
    }
}

/// The films of the Live TV providers as sources of a film's page: one group per provider, one source per copy.
enum IPTVFilmStreams {
    /// Before the provider's name in the group's name; the same in every language, as on Android.
    static let groupNamePrefix = "IPTV · "

    struct Found: Sendable {
        var groups: [AddonStreamGroup] = []
        /// The films whose details aren't known yet.
        var questions: [Question] = []
    }

    /// A film whose details are still to be asked, and the one source they are for.
    struct Question: Sendable {
        let sourceID: UUID
        let filmID: String
        let credentials: IPTVXtreamCredentials
        let groupID: String
        let streamID: String
        fileprivate let containerExtension: String
        /// Nil for a film without copies.
        fileprivate let copy: IPTVFilmCopy?
        fileprivate let measured: IPTVFilmMeasuredQuality?

        /// The source's description with the details in it.
        func line(_ details: IPTVFilmDetails?) -> String {
            guard let copy else { return IPTVFilmLine.quality(containerExtension: containerExtension, details: details) }
            return IPTVFilmLine.copy(copy, details: details, measured: measured)
        }
    }

    /// Reads the stored films only and asks no server. Never on the main actor.
    static func find(
        _ page: IPTVFilmPage,
        store: IPTVFilmStore = .shared,
        library: (String) -> IPTVVODItem? = { IPTVVODLibraryIndex.shared.item(forContentID: $0) },
        details: IPTVFilmDetailsCache = .shared,
        measured: (IPTVFilmCandidate, IPTVFilmCopy) -> IPTVFilmMeasuredQuality? = { _, _ in nil }
    ) -> Found {
        var found = Found()
        for source in LiveTVGlassFilmRefresher.eligibleSources(profileID: page.profileID) {
            guard let server = URL(string: source.playlistURL),
                  let username = source.username, !username.isEmpty,
                  let password = source.password, !password.isEmpty else { continue }
            let credentials = IPTVXtreamCredentials(
                server: server, username: username, password: password, userAgent: source.customUserAgent
            )
            let groupID = StreamSourceOrder.providerGroupID(source.id)
            let groupName = groupNamePrefix + source.name
            var streams: [NuvioStream] = []
            var seen = Set<String>()
            for film in films(of: source, for: page, store: store, library: library) {
                guard let address = IPTVXtreamClient.vodURL(
                    credentials: credentials, streamID: film.streamID, containerExtension: film.containerExtension
                )?.absoluteString else { continue }
                let copies = store.copies(streamID: film.streamID, profileID: page.profileID, sourceID: source.id)
                let ordered: [IPTVFilmCopy?] = copies.isEmpty
                    ? [nil] : IPTVFilmCopies.ordered(copies) { measured(film, $0)?.height }
                // The server plays its first copy by itself, and only that one has details. The order keeps equal copies
                // in the server's own order, so the first that equals it is it.
                let own = copies.isEmpty ? 0 : ordered.firstIndex(of: copies[0])
                let known = details.known(sourceID: source.id, filmID: film.streamID)
                for (index, copy) in ordered.enumerated() {
                    let url = copy.map { IPTVFilmCopies.address(address, accountID: $0.accountID, streamID: $0.streamID) } ?? address
                    // Two sources with one address would be one row to the list.
                    guard seen.insert(url).inserted else { continue }
                    let question = Question(
                        sourceID: source.id, filmID: film.streamID, credentials: credentials, groupID: groupID, streamID: url,
                        containerExtension: film.containerExtension, copy: copy, measured: copy.flatMap { measured(film, $0) }
                    )
                    streams.append(NuvioStream(
                        url: url,
                        name: IPTVFilmTitle.cleanedForDisplay(film.title),
                        description: question.line(index == own ? known ?? nil : nil),
                        addonName: groupName,
                        filename: "\(film.title).\(film.containerExtension)"
                    ))
                    if index == own, known == nil { found.questions.append(question) }
                }
            }
            guard !streams.isEmpty else { continue }
            found.groups.append(AddonStreamGroup(addonId: groupID, displayName: groupName, streams: streams, isLoading: false))
        }
        return found
    }

    private static func films(
        of source: IPTVSource, for page: IPTVFilmPage, store: IPTVFilmStore, library: (String) -> IPTVVODItem?
    ) -> [IPTVFilmCandidate] {
        if let own = page.ownFilm {
            guard own.sourceID == source.id else { return [] }
            func candidate(_ title: String, _ containerExtension: String) -> [IPTVFilmCandidate] {
                [IPTVFilmCandidate(
                    providerID: source.id, streamID: own.streamID, providerName: source.name, tmdbID: nil,
                    title: title, normTitle: "", year: 0, containerExtension: containerExtension
                )]
            }
            if let film = store.film(streamID: own.streamID, profileID: page.profileID, sourceID: source.id) {
                return candidate(film.name, film.containerExtension)
            }
            // The page was opened from the Home rows, before the film list was there.
            return library(page.contentID).map { candidate($0.name, $0.containerExtension ?? "mp4") } ?? []
        }
        let tmdbID = page.tmdbID.map { String($0) }
        let title = IPTVFilmTitle.normalized(page.title ?? "")
        let candidates = store.candidates(
            tmdbID: tmdbID, normTitle: title, year: page.year, providerName: source.name,
            profileID: page.profileID, sourceID: source.id
        )
        return IPTVFilmMatching.matches(candidates, tmdbID: tmdbID, normalizedTitle: title, year: page.year)
    }

    /// The answer of `work`, or nil after `seconds` or when the caller is cancelled, even if `work` goes on regardless.
    static func answer<Value: Sendable>(
        within seconds: TimeInterval, _ work: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        let race = Race<Value>()
        let worker = Task.detached(priority: .userInitiated) { race.finish(await work()) }
        let timer = Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            race.finish(nil)
        }
        defer {
            worker.cancel()
            timer.cancel()
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { race.wait($0) }
        } onCancel: {
            race.finish(nil)
        }
    }

    /// Hands on the first result only.
    private final class Race<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Value??
        private var waiting: CheckedContinuation<Value?, Never>?

        func finish(_ value: Value?) {
            let waiter: CheckedContinuation<Value?, Never>? = lock.withLock {
                guard case .none = result else { return nil }
                result = .some(value)
                defer { waiting = nil }
                return waiting
            }
            waiter?.resume(returning: value)
        }

        func wait(_ continuation: CheckedContinuation<Value?, Never>) {
            let done: Value?? = lock.withLock {
                if case .none = result { waiting = continuation }
                return result
            }
            if case .some(let value) = done { continuation.resume(returning: value) }
        }
    }
}

/// The films' details for as long as the app runs, also that a server had none: it is asked once per film.
final class IPTVFilmDetailsCache: @unchecked Sendable {
    typealias Ask = @Sendable (IPTVFilmStreams.Question) async throws -> IPTVFilmDetails

    static let shared = IPTVFilmDetailsCache()
    /// As on Android.
    static let longestWait: TimeInterval = 4

    private struct Key: Hashable {
        let sourceID: UUID
        let filmID: String
    }

    private let lock = NSLock()
    private var answers: [Key: IPTVFilmDetails?] = [:]

    /// Nil when the film wasn't asked yet; `.some(nil)` when the server had nothing.
    func known(sourceID: UUID, filmID: String) -> IPTVFilmDetails?? {
        lock.withLock { answers[Key(sourceID: sourceID, filmID: filmID)] }
    }

    /// Waits `longestWait` at most. An answer that didn't come in time counts as none; a cancelled wait counts as not asked.
    func details(
        for question: IPTVFilmStreams.Question,
        longestWait: TimeInterval = IPTVFilmDetailsCache.longestWait,
        ask: @escaping Ask = { try await IPTVXtreamClient().loadVODInfo(credentials: $0.credentials, streamID: $0.filmID) }
    ) async -> IPTVFilmDetails? {
        if let known = known(sourceID: question.sourceID, filmID: question.filmID) { return known }
        let answer = await IPTVFilmStreams.answer(within: longestWait) { try? await ask(question) }
        guard !Task.isCancelled else { return nil }
        lock.withLock {
            _ = answers.updateValue(answer, forKey: Key(sourceID: question.sourceID, filmID: question.filmID))
        }
        return answer
    }
}
