import Foundation

/// Which copy of a film to offer first, and how to ask the server for it.
enum IPTVFilmCopies {
    private static let measured4KHeight = 2_000

    /// "4K", "UHD", "2160" or "2160p" as a whole word.
    static func looksLike4K(category: String) -> Bool {
        category.utf8.split { !isLetterOrDigit($0) }.contains {
            ["4k", "uhd", "2160", "2160p"].contains(String(decoding: $0, as: UTF8.self).lowercased())
        }
    }

    /// The copies whose category says 4K first; inside both groups the server's own order stays.
    static func ordered(_ copies: [IPTVFilmCopy]) -> [IPTVFilmCopy] {
        ordered(copies, measuredHeight: { _ in nil })
    }

    /// First the copies that measured as 4K, then the unmeasured ones whose category says 4K, then the rest. A copy that
    /// says 4K but measured smaller is in the rest. The server's own order stays inside each group.
    static func ordered(_ copies: [IPTVFilmCopy], measuredHeight: (IPTVFilmCopy) -> Int?) -> [IPTVFilmCopy] {
        var measured: [IPTVFilmCopy] = []
        var labelled: [IPTVFilmCopy] = []
        var rest: [IPTVFilmCopy] = []
        for copy in copies {
            if let height = measuredHeight(copy) {
                if height >= measured4KHeight { measured.append(copy) } else { rest.append(copy) }
            } else if looksLike4K(category: copy.category) {
                labelled.append(copy)
            } else {
                rest.append(copy)
            }
        }
        return measured + labelled + rest
    }

    /// `base` is the film's own address without a query. The server takes the copy as a wish: it may still play another one.
    static func address(_ base: String, accountID: Int, streamID: String) -> String {
        "\(base)?m3u_account_id=\(accountID)&stream_id=\(encoded(streamID))"
    }

    /// Like Java's URLEncoder, but %20 for a space.
    private static func encoded(_ text: String) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var result: [UInt8] = []
        for byte in text.utf8 {
            if isLetterOrDigit(byte) || ".-*_".utf8.contains(byte) {
                result.append(byte)
            } else {
                result += [UInt8(ascii: "%"), hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: return true
        default: return false
        }
    }
}
