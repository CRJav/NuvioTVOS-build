import Foundation

/// What was seen while the copies of a profile's films played (Android `LiveTvVodCopyQualityStore`), oldest first, so that
/// the oldest goes when there are too many. Any thread. Only a recognised provider copy is written, so never with the
/// switch off.
struct IPTVFilmQualityStore {
    /// As on Android.
    static let limit = 2_000

    /// One load-change-save at a time, whichever instance does it.
    private static let lock = NSLock()

    /// Short names: tvOS allows an app little room in its settings.
    private struct Entry: Codable {
        let key: String
        let quality: IPTVFilmMeasuredQuality

        enum CodingKeys: String, CodingKey {
            case key = "k", quality = "q"
        }
    }

    private let defaults: UserDefaults

    init?(profileID: String) {
        guard let defaults = LiveTVGlassStores.defaults(profileID: profileID) else { return nil }
        self.defaults = defaults
    }

    static func key(sourceID: UUID, filmID: String, accountID: Int, copyStreamID: String) -> String {
        "\(sourceID.uuidString):\(filmID):\(accountID):\(copyStreamID)"
    }

    /// Nil for a film without copies.
    static func key(of played: IPTVFilmPlayedCopy) -> String? {
        guard let accountID = played.accountID, let copyStreamID = played.copyStreamID else { return nil }
        return key(sourceID: played.sourceID, filmID: played.filmID, accountID: accountID, copyStreamID: copyStreamID)
    }

    func load() -> [String: IPTVFilmMeasuredQuality] {
        Dictionary(Self.lock.withLock { entries() }.map { ($0.key, $0.quality) }, uniquingKeysWith: { $1 })
    }

    /// For `IPTVFilmStreams.find`: the stored values, read once.
    static func lookup(profileID: String) -> (IPTVFilmCandidate, IPTVFilmCopy) -> IPTVFilmMeasuredQuality? {
        let measured = Self(profileID: profileID)?.load() ?? [:]
        return { film, copy in
            measured[key(sourceID: film.providerID, filmID: film.streamID, accountID: copy.accountID, copyStreamID: copy.streamID)]
        }
    }

    /// A copy recorded again becomes the newest.
    func record(_ quality: IPTVFilmMeasuredQuality, for key: String) {
        Self.lock.withLock {
            let kept = entries().filter { $0.key != key } + [Entry(key: key, quality: quality)]
            save(Array(kept.suffix(Self.limit)))
        }
    }

    func remove(sourceID: UUID) {
        Self.lock.withLock {
            let all = entries()
            let kept = all.filter { !$0.key.hasPrefix("\(sourceID.uuidString):") }
            if kept.count != all.count { save(kept) }
        }
    }

    private func entries() -> [Entry] {
        LiveTVGlassStores.loadJSON([Entry].self, key: LiveTVGlassStores.filmQualityKey, defaults: defaults) ?? []
    }

    private func save(_ entries: [Entry]) {
        LiveTVGlassStores.saveJSON(entries, isEmpty: entries.isEmpty, key: LiveTVGlassStores.filmQualityKey, defaults: defaults)
    }
}

extension IPTVFilmMeasuredQuality {
    private static let smallest4KWidth = 3_000

    /// From what the player reports; nil while the size of the decoded picture isn't known.
    static func of(
        width: Int, height: Int, videoCodec: String?, dynamicRange: String?, audioCodec: String?, audioChannels: Int?
    ) -> Self? {
        guard width > 0, height > 0 else { return nil }
        func known(_ name: String?) -> String? { name?.lowercased() == "unknown" ? nil : name }
        return Self(
            width: width,
            height: height,
            videoCodec: IPTVFilmLine.videoCodec(known(videoCodec)),
            hdr: IPTVFilmLine.hdr(dynamicRange),
            audioCodec: IPTVFilmLine.audioCodec(known(audioCodec)),
            audioChannels: audioChannels
        )
    }

    /// The notice for a copy whose category says 4K and that isn't; nil for every other.
    func mismatchNotice(category: String) -> String? {
        guard let width, width < Self.smallest4KWidth, IPTVFilmCopies.looksLike4K(category: category) else { return nil }
        return L10n.format(
            "iptv_copy_mismatch_message",
            fallback: "Dispatcharr played a different copy (%1$s)",
            IPTVFilmLine.resolution(height) ?? "SD"
        )
    }
}
