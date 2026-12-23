import SwiftUI
import UIKit

/// Streaming Home page tint (2.3 T19): while the inset card owns the backdrop, Home's page shows a
/// dark tint of the card's picture instead of the picture itself (Android f017f4c63
/// `FolderNetflixTint.kt` `netflixPageTint` / `loadNetflixPageTint`, sampled as
/// `ClassicFocusGradientBackdrop.kt` `sampledProminentColor` + `stabilizeBackdropColor`).
/// Used only on the switch path (`TVHomeView.showsStreamingHomeCard`).
enum StreamingHomePageTint {
    /// Android `NETFLIX_DEFAULT_PAGE_TINT` #1D1C38: shown until a sample exists.
    static let defaultTint = Color(red: 0x1D / 255.0, green: 0x1C / 255.0, blue: 0x38 / 255.0)
    static let maxSaturation: Double = 0.50
    static let value: Double = 0.22
    /// Android draws the picture at 72 x 72 before sampling.
    private static let sampleSide = 72

    @MainActor private static var memo: [URL: Color] = [:]

    /// Pure: a dark page tint from a sampled colour (0...255 per channel). Keeps the hue, caps the
    /// saturation at 0.50, sets the brightness to 0.22 (hand-written HSV, as Android).
    static func tint(red: Int, green: Int, blue: Int) -> Color {
        let r = Double(min(max(red, 0), 255)) / 255
        let g = Double(min(max(green, 0), 255)) / 255
        let b = Double(min(max(blue, 0), 255)) / 255
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC
        var hue: Double
        if delta == 0 {
            hue = 0
        } else if maxC == r {
            hue = 60 * ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        } else if maxC == g {
            hue = 60 * (((b - r) / delta) + 2)
        } else {
            hue = 60 * (((r - g) / delta) + 4)
        }
        if hue < 0 { hue += 360 }
        hue = min(max(hue, 0), 359.99)
        let saturation = maxC == 0 ? 0 : delta / maxC
        return Color(hue: hue / 360, saturation: min(saturation, maxSaturation), brightness: value)
    }

    /// The weighted mean colour of the image's vivid, visible pixels, stabilised; nil when none
    /// count. Returns sRGB components 0...1. The image is redrawn at 72 x 72 RGBA first.
    static func sampledProminentColor(_ image: UIImage) -> (red: Double, green: Double, blue: Double)? {
        guard let cgImage = image.cgImage else { return nil }
        let side = sampleSide
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: side * bytesPerRow)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        let step = max(1, side / 14)
        var weightedRed = 0.0
        var weightedGreen = 0.0
        var weightedBlue = 0.0
        var totalWeight = 0.0
        for y in stride(from: 0, to: side, by: step) {
            for x in stride(from: 0, to: side, by: step) {
                let offset = y * bytesPerRow + x * 4
                let alphaByte = Double(pixels[offset + 3])
                let alpha = alphaByte / 255
                if alpha < 0.35 { continue }
                // Un-premultiply to Android's straight ARGB channels.
                let red = min(255, (Double(pixels[offset]) * 255 / alphaByte).rounded())
                let green = min(255, (Double(pixels[offset + 1]) * 255 / alphaByte).rounded())
                let blue = min(255, (Double(pixels[offset + 2]) * 255 / alphaByte).rounded())
                let maxC = max(red, green, blue)
                let value = maxC / 255
                if value < 0.08 { continue }
                let saturation = maxC == 0 ? 0 : (maxC - min(red, green, blue)) / maxC
                let weight = alpha * (0.35 + saturation * 1.65) * (0.50 + value)
                weightedRed += red * weight
                weightedGreen += green * weight
                weightedBlue += blue * weight
                totalWeight += weight
            }
        }
        guard totalWeight > 0 else { return nil }
        return stabilize(
            red: weightedRed / totalWeight / 255,
            green: weightedGreen / totalWeight / 255,
            blue: weightedBlue / totalWeight / 255
        )
    }

    /// Android `stabilizeBackdropColor`: relative luminance < 0.16 moves 0.34 toward white,
    /// > 0.72 moves 0.32 toward black; the lerp runs in Oklab as Compose's `lerp` does.
    static func stabilize(red: Double, green: Double, blue: Double) -> (red: Double, green: Double, blue: Double) {
        let color = (red: red, green: green, blue: blue)
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        if luminance < 0.16 { return oklabLerp(color, (1, 1, 1), 0.34) }
        if luminance > 0.72 { return oklabLerp(color, (0, 0, 0), 0.32) }
        return color
    }

    /// The tint for `url`: the picture from `BackdropImageCache`, sampled, made dark. Memoised per
    /// URL; nil on any failure.
    @MainActor static func load(url: URL) async -> Color? {
        if let known = memo[url] { return known }
        guard let image = await BackdropImageCache.shared.image(for: url) else { return nil }
        let sampled = await Task.detached(priority: .utility) { () -> (red: Double, green: Double, blue: Double)? in
            return sampledProminentColor(image)
        }.value
        guard let sampled else { return nil }
        let result = tint(
            red: Int(sampled.red * 255),
            green: Int(sampled.green * 255),
            blue: Int(sampled.blue * 255)
        )
        memo[url] = result
        return result
    }

    // MARK: - Oklab (Compose `lerp` works in Oklab)

    private static func linear(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func encoded(_ c: Double) -> Double {
        let v = c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
        return min(max(v, 0), 1)
    }

    private static func oklab(_ c: (red: Double, green: Double, blue: Double)) -> (Double, Double, Double) {
        let r = linear(c.red), g = linear(c.green), b = linear(c.blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func oklabLerp(
        _ start: (red: Double, green: Double, blue: Double),
        _ stop: (red: Double, green: Double, blue: Double),
        _ fraction: Double
    ) -> (red: Double, green: Double, blue: Double) {
        let a = oklab(start), b = oklab(stop)
        let L = a.0 + (b.0 - a.0) * fraction
        let A = a.1 + (b.1 - a.1) * fraction
        let B = a.2 + (b.2 - a.2) * fraction
        let l = pow(L + 0.3963377774 * A + 0.2158037573 * B, 3)
        let m = pow(L - 0.1055613458 * A - 0.0638541728 * B, 3)
        let s = pow(L - 0.0894841775 * A - 1.2914855480 * B, 3)
        return (red: encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                green: encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                blue: encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s))
    }
}
