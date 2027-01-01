import Foundation

/// A colour in sRGB, each part 0 to 1.
public struct SportsColor: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `#rrggbb` or `rrggbb`; nil for anything else.
    public init?(hex: String?) {
        guard let value = SportsCompetitor.colorValue(hex: hex) else { return nil }
        self.init(value: value)
    }

    init(value: UInt32) {
        self.init(
            red: Double(value >> 16 & 0xFF) / 255,
            green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// The brightness the eye sees, 0 (black) to 1 (white), as WCAG defines it.
    public var luminance: Double {
        let linear = linear
        return 0.2126 * linear.red + 0.7152 * linear.green + 0.0722 * linear.blue
    }

    /// The contrast of white text on this colour, 1 to 21. WCAG asks for 4.5.
    public var whiteTextContrast: Double {
        1.05 / (luminance + 0.05)
    }

    /// This colour (`amount` 0) on its way to `other` (`amount` 1), as a gradient draws it.
    public func mixed(with other: SportsColor, amount: Double) -> SportsColor {
        SportsColor(
            red: red + (other.red - red) * amount,
            green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount
        )
    }
}

/// The two colours of a game card. Each side's colour fades into `fadeEnd`, and white text is readable on all of it.
public struct SportsCardColors: Hashable, Sendable {
    /// The side named first (away), or the league's colour when the game has no sides.
    public let first: SportsColor
    public let second: SportsColor

    /// The near-black both colours fade into.
    public static let fadeEnd = SportsColor(value: 0x0B0D12)

    public init(game: SportsGame) {
        let sides = game.competitors
        self.init(first: sides.first, second: sides.count > 1 ? sides[1] : nil, leagueKey: game.leagueKey)
    }

    /// A side shows its main colour, else its second one, else the colour of its sport. When both sides look
    /// alike, the second side takes its other colour, unless that one looks like the first side too.
    public init(first: SportsCompetitor?, second: SportsCompetitor?, leagueKey: String) {
        let fallback = Self.fallback(leagueKey: leagueKey)
        let firstColor = (Self.colors(of: first).first ?? fallback).tonedForCard
        let options = Self.colors(of: second).map(\.tonedForCard)
        let main = options.first ?? fallback.tonedForCard
        self.first = firstColor
        self.second = ([main] + options.dropFirst()).first { !$0.looksLike(firstColor) } ?? main
    }

    private static func colors(of side: SportsCompetitor?) -> [SportsColor] {
        [side?.color, side?.alternateColor].compactMap { SportsColor(hex: $0) }
    }

    /// For a team without colours, and for races and fights.
    private static func fallback(leagueKey: String) -> SportsColor {
        switch leagueKey.prefix(while: { $0 != "/" }) {
        case "football": SportsColor(value: 0x3F6B3A)
        case "basketball": SportsColor(value: 0xA85420)
        case "baseball": SportsColor(value: 0x2F5688)
        case "hockey": SportsColor(value: 0x2B6F8C)
        case "soccer": SportsColor(value: 0x1F7050)
        case "racing": SportsColor(value: 0xA02A25)
        case "mma": SportsColor(value: 0x7E3434)
        default: SportsColor(value: 0x4C5566)
        }
    }
}

extension SportsColor {
    /// Darker than this can't be told from the near-black end of the card.
    static let darkestOnCard = 0.045
    /// White text has a contrast of 4.56 on this. A mix of two colours is never brighter than the brighter
    /// one, so the limit holds for the whole fade too.
    static let brightestOnCard = 0.18
    /// Oklab distance under which two colours look alike side by side.
    static let alikeDistance = 0.09

    /// Near-black lifted and light colours toned down, both keeping their hue.
    var tonedForCard: SportsColor {
        // Almost black has no hue worth keeping: lifted, a trace of red would turn into plain red.
        let base = max(red, green, blue) < 0.1 ? SportsColor(value: 0x1C1D20) : self
        let wanted = min(max(base.luminance, Self.darkestOnCard), Self.brightestOnCard)
        return base.luminance == wanted ? base : base.scaled(by: wanted / base.luminance)
    }

    func looksLike(_ other: SportsColor) -> Bool {
        let (a, b) = (oklab, other.oklab)
        return ((a.0 - b.0) * (a.0 - b.0) + (a.1 - b.1) * (a.1 - b.1) + (a.2 - b.2) * (a.2 - b.2)).squareRoot() < Self.alikeDistance
    }

    private func scaled(by factor: Double) -> SportsColor {
        func encoded(_ part: Double) -> Double {
            let part = min(part * factor, 1)
            return part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
        }
        let linear = linear
        return SportsColor(red: encoded(linear.red), green: encoded(linear.green), blue: encoded(linear.blue))
    }

    private var linear: (red: Double, green: Double, blue: Double) {
        func decoded(_ part: Double) -> Double {
            part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
        }
        return (decoded(red), decoded(green), decoded(blue))
    }

    /// Oklab, where equal distances look about equally different.
    private var oklab: (Double, Double, Double) {
        let (r, g, b) = linear
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        )
    }
}
