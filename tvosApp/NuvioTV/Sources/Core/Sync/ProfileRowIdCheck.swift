import CryptoKit
import Foundation

/// One row of the account's profile list, read only for its own row id (2.4 T90). Kept apart from `RemoteProfile`, so
/// an id that is missing, null or of another type can never drop a profile or change the list.
struct ProfileRowIdReading: Decodable {
    let profileIndex: Int
    /// Text or a whole number, as text. Nil for anything else.
    let rowId: String?

    private enum CodingKeys: String, CodingKey {
        case profileIndex
        case id
    }

    init(profileIndex: Int, rowId: String?) {
        self.profileIndex = profileIndex
        self.rowId = rowId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profileIndex = try container.decode(Int.self, forKey: .profileIndex)
        if let text = try? container.decode(String.self, forKey: .id) {
            rowId = text.isEmpty ? nil : text
        } else if let number = try? container.decode(Int64.self, forKey: .id) {
            rowId = String(number)
        } else {
            rowId = nil
        }
    }
}

/// 2.4 T90: measures whether the account gives each profile a row id that stays the same. It only measures: nothing in
/// the app reads the result, and no profile, key, login or setting depends on it.
///
/// Export Diagnostics carries one line per profile number: `profile 3 rowId=yes same=yes changed=0`.
/// - `rowId`: the last list that held this number had an id for it.
/// - `same`: that reading against the one before it; `first` when there was none. No id twice running is `yes`; an id
///   that goes away or comes back is `no`.
/// - `changed`: how often `same` was `no` since the first reading, so a later `yes` does not hide it.
///
/// A number missing from a list keeps its last reading, so a profile that is deleted and made again is compared with the
/// old one. Only hashes are kept, per account, in one key of this device's defaults that no sync reads.
enum ProfileRowIdCheck {
    static let storageKey = "nuvio.tv.profileRowIdCheck.v1"
    private static let logSource = "ProfileRowId"

    private struct Entry: Codable {
        /// Nil: the row had no id.
        var hash: String?
        var same: String
        var changed: Int
        var readAt: Date
    }

    private struct Stored: Codable {
        var accounts: [String: [Int: Entry]] = [:]
        /// The account whose list was read last: the one Export shows.
        var latest = ""
    }

    /// On the main actor, so two pulls that end together cannot lose a reading. No lock is held at the write.
    @MainActor
    static func note(
        _ readings: [ProfileRowIdReading],
        account: String,
        in defaults: UserDefaults = .standard,
        now: Date = Date()
    ) {
        guard !readings.isEmpty else { return }
        let accountHash = hash(account)
        var stored = load(from: defaults)
        var entries = stored.accounts[accountHash] ?? [:]
        var seen: Set<Int> = []
        for reading in readings where seen.insert(reading.profileIndex).inserted {
            let idHash = reading.rowId.map { hash("\(accountHash)\n\($0)") }
            guard let last = entries[reading.profileIndex] else {
                entries[reading.profileIndex] = Entry(hash: idHash, same: "first", changed: 0, readAt: now)
                continue
            }
            let isSame = last.hash == idHash
            entries[reading.profileIndex] = Entry(
                hash: idHash,
                same: isSame ? "yes" : "no",
                changed: last.changed + (isSame ? 0 : 1),
                readAt: now
            )
        }
        stored.accounts[accountHash] = entries
        stored.latest = accountHash
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: storageKey)
    }

    /// One line per profile number, dated with the last list that held it. No id, hash, name or account.
    static func exportLines(from defaults: UserDefaults = .standard) -> [PlaybackDiagnosticsExportReport.LogLine] {
        let stored = load(from: defaults)
        return (stored.accounts[stored.latest] ?? [:]).sorted { $0.key < $1.key }.map { number, entry in
            PlaybackDiagnosticsExportReport.LogLine(
                timestamp: entry.readAt,
                source: logSource,
                message: "profile \(number) rowId=\(entry.hash == nil ? "no" : "yes") same=\(entry.same) changed=\(entry.changed)"
            )
        }
    }

    private static func load(from defaults: UserDefaults) -> Stored {
        guard let data = defaults.data(forKey: storageKey),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return Stored() }
        return stored
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
