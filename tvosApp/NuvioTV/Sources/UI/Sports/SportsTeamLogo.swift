import SwiftUI
import UIKit

/// The logo of a team as large as `size`, and `name` until it is there or when there is none.
struct SportsTeamLogo: View {
    /// What the logo stands on.
    enum Ground {
        /// ESPN's variant for dark backgrounds comes first, then the logo itself.
        case dark
        /// A white circle as large as `size`, drawn by the caller: the logo itself at 75 % of it, `name` in near black.
        case whiteCircle
    }

    let address: String?
    let name: String
    let size: CGFloat
    var ground = Ground.dark

    private struct Loaded {
        let address: String
        let image: UIImage
    }

    @State private var loaded: Loaded?

    /// The same for every size, as the cache keeps one picture per address.
    private static let maxPixelSize: CGFloat = 208

    var body: some View {
        Group {
            if let picture {
                Image(uiImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: pictureSize, height: pictureSize)
            } else if ground == .whiteCircle {
                // May get smaller than any other text of a card: four letters do not fit a small circle.
                Text(name)
                    .font(.system(size: max(SportsCardLook.smallestText, size * 0.28), weight: .bold))
                    .foregroundColor(Self.nearBlack)
                    .lineLimit(1)
                    .minimumScaleFactor(0.3)
                    .frame(width: size * 0.86)
            } else {
                Text(name)
                    .font(LiveTVGlassTokens.labelSmall)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(width: size, height: size)
        .task(id: address) { await load() }
    }

    private static let nearBlack = Color(red: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x11 / 255.0)

    private var pictureSize: CGFloat { ground == .whiteCircle ? size * 0.75 : size }

    /// Never that of the address before: the game of a card can change.
    private var picture: UIImage? {
        if let loaded, loaded.address == address { return loaded.image }
        for url in Self.urls(for: address, on: ground) {
            if let cached = IPTVLogoImageCache.shared.cachedImage(for: url) { return cached }
        }
        return nil
    }

    private func load() async {
        guard let address else { return }
        for url in Self.urls(for: address, on: ground) {
            let image = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: Self.maxPixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                loaded = Loaded(address: address, image: image)
                return
            }
        }
    }

    /// The best first (SportsBrowseScreens.kt:2049-2051).
    private static func urls(for address: String?, on ground: Ground) -> [URL] {
        guard let address else { return [] }
        var addresses = [address]
        if ground == .dark, address.contains("a.espncdn.com/i/teamlogos/"), address.contains("/500/") {
            addresses.insert(address.replacingOccurrences(of: "/500/", with: "/500-dark/"), at: 0)
        }
        return addresses.compactMap { URL(string: $0) }
    }
}
