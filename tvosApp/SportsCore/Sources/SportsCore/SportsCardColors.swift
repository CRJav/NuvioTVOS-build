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
        0.2126 * Self.decoded(red) + 0.7152 * Self.decoded(green) + 0.0722 * Self.decoded(blue)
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

/// The two colours of a game card. Each glows from its upper corner over the dark base, and white text is readable on all of it.
public struct SportsCardColors: Hashable, Sendable {
    /// The side named first (away), on the left.
    public let first: SportsColor
    public let second: SportsColor

    /// The base under both colours, top to bottom.
    public static let baseTop = SportsColor(value: 0x191A21)
    public static let baseBottom = SportsColor(value: 0x0C0D12)

    /// The near-black the colour of a fight card fades into.
    public static let fadeEnd = SportsColor(value: 0x0B0D12)

    /// A game without two sides (a race) has the fixed colours of its poster.
    public init(game: SportsGame) {
        let sides = game.competitors
        if sides.count != 2, let poster = SportsPoster.poster(forLeagueKey: game.leagueKey),
           let fixed = Self.fixed(posterKey: poster.key) {
            self = fixed
        } else {
            self.init(first: sides.first, second: sides.count > 1 ? sides[1] : nil, leagueKey: game.leagueKey)
        }
    }

    /// A side shows its main colour, else its second one, else the colour of its sport. When both sides look
    /// alike, the second side takes its other colour, unless that one looks like the first side too.
    public init(first: SportsCompetitor?, second: SportsCompetitor?, leagueKey: String) {
        let fallback = Self.fallback(leagueKey: leagueKey)
        let firstColor = (Self.colors(of: first).first ?? fallback).washed
        let options = Self.colors(of: second).map(\.washed)
        let main = options.first ?? fallback.washed
        self.first = firstColor
        self.second = ([main] + options.dropFirst()).first { !$0.looksLike(firstColor) } ?? main
    }

    private init(fixed first: UInt32, _ second: UInt32) {
        self.first = SportsColor(value: first).washed
        self.second = SportsColor(value: second).washed
    }

    /// The colours of a poster that shows no two sides; nil for an unknown key.
    public static func fixed(posterKey: String) -> SportsCardColors? { fixedByPosterKey[posterKey] }

    private static let fixedByPosterKey: [String: SportsCardColors] = [
        "futbol": SportsCardColors(fixed: 0x1F7A45, 0x0B5D8A),
        "nfl": SportsCardColors(fixed: 0x1E4FA3, 0xB80F30),
        "cfb": SportsCardColors(fixed: 0xB4531A, 0x2B5A9B),
        "nba": SportsCardColors(fixed: 0x1D54B0, 0xC8102E),
        "mlb": SportsCardColors(fixed: 0x0B3F8F, 0xB80F30),
        "nhl": SportsCardColors(fixed: 0x0F766E, 0x52525B),
        "f1": SportsCardColors(fixed: 0xC50D08, 0x4B4F57),
        "boxing": SportsCardColors(fixed: 0xA3161C, 0x9A6A10),
        "mma": SportsCardColors(fixed: 0x6D28B0, 0xB3131B),
        "wwe": SportsCardColors(fixed: 0xB3131B, 0x52525B),
    ]

    private static func colors(of side: SportsCompetitor?) -> [SportsColor] {
        [side?.color, side?.alternateColor].compactMap { SportsColor(hex: $0) }
    }

    /// For a team without colours.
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
    /// White text has a contrast of 4.56 on this. A mix of two colours is never brighter than the brighter
    /// one, so the limit holds everywhere on the card.
    static let brightestOnCard = 0.18
    /// Distance under which two colours look alike side by side.
    static let alikeDistance = 0.4
    /// What black becomes, and a white or light grey.
    private static let black = SportsColor(value: 0x52525B)
    private static let grey = SportsColor(value: 0x757B83)

    /// The colour as a card shows it: a dark one lifted, a glaring one calmed, a bright one darkened, all keeping their hue.
    var washed: SportsColor {
        var color = self
        if luminance < 0.05 {
            // Almost black has no hue worth keeping.
            if highest < 0.12 || saturation < 0.25 { return Self.black.capped }
            let factor = max(1, 0.62 / highest)
            color = color.mapped { min(1, $0 * factor) }
        }
        color = color.calmed
        return (color.luminance > Self.brightestOnCard && color.saturation < 0.25 ? Self.grey : color).capped
    }

    func looksLike(_ other: SportsColor) -> Bool {
        let (r, g, b) = (red - other.red, green - other.green, blue - other.blue)
        let meanRed = (red + other.red) / 2
        return ((2 + meanRed) * r * r + 4 * g * g + (3 - meanRed) * b * b).squareRoot() < Self.alikeDistance
    }

    private var highest: Double { max(red, green, blue) }

    private var saturation: Double {
        highest > 0 ? (highest - min(red, green, blue)) / highest : 0
    }

    /// Less bright and less saturated, a pure blue the most.
    private var calmed: SportsColor {
        let highest = highest, saturation = saturation
        guard highest > 0 else { return self }
        let blueness = min(1, max(0, ((blue - max(red, green)) / highest - 0.5) / 0.5))
        let bright = min(highest, 0.86 - 0.2 * blueness)
        let keep = saturation > 0 ? min(1, (0.95 - 0.15 * blueness) / saturation) : 1
        return mapped { min(1, max(0, bright * (1 - (highest - $0) / highest * keep))) }
    }

    /// At most as bright as `brightestOnCard`.
    private var capped: SportsColor {
        let luminance = luminance
        guard luminance > Self.brightestOnCard else { return self }
        return mapped { Self.encoded(Self.decoded($0) * Self.brightestOnCard / luminance) }
    }

    private func mapped(_ change: (Double) -> Double) -> SportsColor {
        SportsColor(red: change(red), green: change(green), blue: change(blue))
    }

    private static func encoded(_ part: Double) -> Double {
        part <= 0.0031308 ? part * 12.92 : 1.055 * pow(part, 1 / 2.4) - 0.055
    }

    private static func decoded(_ part: Double) -> Double {
        part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
    }
}
