import SwiftUI

/// Streaming Home: the details under the focused Home row (1.2 design §1.4, §1.11; R13).
/// Drawn only in the focused row's details slot (`StreamingHome.detailsHeight`), from what
/// `TVHomeView.scheduleHeroSettle` publishes. Fixed height, top-aligned and clipped: it never grows a row.
struct StreamingHomeDetailsBlock: View {
    enum Content {
        /// A catalog title: metadata line and up to 3 synopsis lines.
        case title(NuvioMeta)
        /// A Continue Watching entry: the card's episode line and bold time left, no synopsis.
        case continueWatching(ContinueWatchingItem)
        /// A collection folder card: its art and name, no synopsis, no catalog or metadata fetch.
        case folder(TVCollectionFolderItem)
    }

    let content: Content
    var leadingPadding: CGFloat = TVLayout.rowLeading
    @AppStorage(SettingsKey.hideUnwatchedEpisodeTitles) private var hideUnwatchedEpisodeTitles = false

    /// Vertical budget: 24 pt gap under the tiles, then the metadata line and the lines below it.
    private static let topGap: CGFloat = 24
    private static let lineSpacing: CGFloat = 6
    private static let folderArtHeight: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            switch content {
            case .title(let meta):
                TVHeroMetaLine(meta: meta)
                if let description = meta.description, !description.isEmpty {
                    Text(description)
                        .font(.appFont(size: 24, weight: .regular))
                        .foregroundColor(.white)
                        .lineLimit(3)
                        .frame(maxWidth: 900, alignment: .leading)
                }
            case .continueWatching(let item):
                let labels = TVContinueWatchingCardLabels.labels(for: item)
                Text(episodeLine(for: item))
                    .font(.appFont(size: 22, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(item.isUpNextEntry ? labels.badge : labels.remaining)
                    .font(.appFont(size: 24, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            case .folder(let folder):
                HStack(alignment: .center, spacing: 18) {
                    folderArt(folder)
                    Text(folder.title.isEmpty ? "Folder" : folder.title)
                        .font(.appFont(size: 22, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
            }
        }
        .padding(.top, Self.topGap)
        .padding(.leading, leadingPadding)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: StreamingHome.detailsHeight, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }

    /// The Continue Watching card's episode line: "S1 E3 · Title"; only the code for an up-next episode while
    /// unwatched titles are hidden; the title's name for a movie.
    private func episodeLine(for item: ContinueWatchingItem) -> String {
        let line = item.isUpNextEntry && hideUnwatchedEpisodeTitles
            ? item.episodeLabel
            : item.episodeDisplayLine
        return line ?? item.meta.name
    }

    /// Art from a URL the folder item already carries: title logo, else cover image, else cover emoji.
    @ViewBuilder
    private func folderArt(_ folder: TVCollectionFolderItem) -> some View {
        let cover = folder.coverImageUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let emoji = folder.coverEmoji?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let logo = folder.preferredTitleLogoURLString, let url = URL(string: logo) {
            CachedRemoteImage(url: url, displayLength: 240) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Color.clear
            }
            .frame(maxWidth: 240, maxHeight: Self.folderArtHeight, alignment: .leading)
        } else if !cover.isEmpty, let url = URL(string: cover) {
            CachedRemoteImage(url: url, displayLength: 107) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.08)
            }
            .frame(width: Self.folderArtHeight * 16 / 9, height: Self.folderArtHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if !emoji.isEmpty {
            Text(emoji)
                .font(.system(size: 44))
        }
    }
}
