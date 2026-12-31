import Foundation

/// 2.5 T7: the words about a provider's film list, on its card and in its menu (Android vodStatusLine,
/// LiveTvProviderCardsSettingsScreen.kt:490-500, and LiveTvChannelMenu.kt:765-780).
enum LiveTVGlassFilmText {
    /// The card's line. An error only while no list was ever loaded.
    static func cardLine(_ remembered: IPTVFilmRemembered?) -> String {
        if let remembered, remembered.lastSuccessMs != nil {
            return L10n.format(
                "livetv_cards_vod_count",
                fallback: "VOD: %1$s movies",
                LiveTVGlassRefreshFormat.grouped(remembered.count)
            )
        }
        if let error = remembered?.lastError {
            return L10n.format("livetv_cards_vod_last_error", fallback: "VOD: last error: %1$s", error)
        }
        return L10n.string("livetv_cards_vod_not_downloaded", fallback: "VOD: not downloaded yet")
    }

    /// The menu's line: the count, then the last error, else `lastRefreshed` (the time of the last success, or "never
    /// refreshed").
    static func menuLine(_ remembered: IPTVFilmRemembered?, lastRefreshed: String) -> String {
        let count = L10n.format(
            "livetv_provider_menu_movies_count", fallback: "Movies: %1$d", remembered?.count ?? 0
        )
        guard let error = remembered?.lastError else { return count + " — " + lastRefreshed }
        return count + " — " + L10n.string("livetv_provider_menu_movies_last_error", fallback: "last error:") + " " + error
    }
}
