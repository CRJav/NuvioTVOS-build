import SwiftUI
import UIKit

/// The logo of a team as large as `size`, and `name` until it is there or when there is none. ESPN's variant for dark
/// backgrounds comes first, then the logo itself.
struct SportsTeamLogo: View {
    let address: String?
    let name: String
    let size: CGFloat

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

    /// Never that of the address before: the game of a card can change.
    private var picture: UIImage? {
        if let loaded, loaded.address == address { return loaded.image }
        for url in Self.urls(for: address) {
            if let cached = IPTVLogoImageCache.shared.cachedImage(for: url) { return cached }
        }
        return nil
    }

    private func load() async {
        guard let address else { return }
        for url in Self.urls(for: address) {
            let image = await IPTVLogoImageCache.shared.loadImage(for: url, maxPixelSize: Self.maxPixelSize)
            guard !Task.isCancelled else { return }
            if let image {
                loaded = Loaded(address: address, image: image)
                return
            }
        }
    }

    /// The best first (SportsBrowseScreens.kt:2049-2051).
    private static func urls(for address: String?) -> [URL] {
        guard let address else { return [] }
        var addresses = [address]
        if address.contains("a.espncdn.com/i/teamlogos/"), address.contains("/500/") {
            addresses.insert(address.replacingOccurrences(of: "/500/", with: "/500-dark/"), at: 0)
        }
        return addresses.compactMap { URL(string: $0) }
    }
}
