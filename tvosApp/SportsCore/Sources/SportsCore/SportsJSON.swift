import Foundation

/// One object of an ESPN answer, read leniently: a missing value or one of the wrong type is nil, never an error.
struct SportsJSONObject {
    private let values: [String: Any]

    init?(_ value: Any?) {
        guard let values = value as? [String: Any] else { return nil }
        self.values = values
    }

    /// The top object of `data`; nil when it is not readable JSON or not an object.
    init?(data: Data) {
        self.init(try? JSONSerialization.jsonObject(with: data))
    }

    func contains(_ key: String) -> Bool {
        values[key] != nil
    }

    func object(_ key: String) -> SportsJSONObject? {
        SportsJSONObject(values[key])
    }

    func array(_ key: String) -> [Any]? {
        values[key] as? [Any]
    }

    /// The objects of an array; entries of another type are left out.
    func objects(_ key: String) -> [SportsJSONObject] {
        (array(key) ?? []).compactMap { SportsJSONObject($0) }
    }

    /// A text that is not blank, or a number written as text (ESPN sends some ids and scores both ways).
    func text(_ key: String) -> String? {
        SportsJSONValue.text(values[key])
    }

    /// `true` or `false`, also when written as text. The number 1 is not `true`.
    func bool(_ key: String) -> Bool? {
        SportsJSONValue.bool(values[key])
    }

    /// A number, or a text that holds one, without its decimals; nil when it does not fit in an `Int`.
    func int(_ key: String) -> Int? {
        text(key).flatMap { Double($0) }.flatMap { SportsJSONValue.int($0) }
    }
}

/// Single values of an ESPN answer.
enum SportsJSONValue {
    static func text(_ value: Any?) -> String? {
        if let string = value as? String {
            return string.allSatisfy(\.isWhitespace) ? nil : string
        }
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        let double = number.doubleValue
        guard double.isFinite else { return nil }
        // 17.0 reads as "17", like 17.
        return Int64(exactly: double).map { String($0) } ?? String(double)
    }

    static func bool(_ value: Any?) -> Bool? {
        if let string = value as? String {
            return string == "true" ? true : string == "false" ? false : nil
        }
        guard let number = value as? NSNumber, isBool(number) else { return nil }
        return number.boolValue
    }

    /// `double` without its decimals; nil for NaN, infinity and anything outside `Int`, which would crash `Int(_:)`.
    static func int(_ double: Double) -> Int? {
        Int(exactly: double.rounded(.towardZero))
    }

    /// Foundation hands out `true` and `1` both as NSNumber, and `as? Bool` accepts both on Apple
    /// platforms. Only the number's own storage type tells them apart.
    private static func isBool(_ number: NSNumber) -> Bool {
        String(cString: number.objCType) == String(cString: NSNumber(value: true).objCType)
    }
}
