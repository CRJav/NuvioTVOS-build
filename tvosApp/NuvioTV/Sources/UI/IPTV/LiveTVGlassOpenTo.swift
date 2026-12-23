/// "Open Live TV to" and "Preview before full screen" decisions (2.2.1 T7). Pure logic (stdlib only; run locally
/// per cookbook C0007). Used only by the glass screen and its model, which run with the "Nuvio Home Live TV" switch on.
enum LiveTVGlassOpenToRules {
    /// Android liveTvDestinationFor (livetv-core LiveTvOpenTo.kt:62-74): the destination `openTo` means, given the
    /// stored `lastLeftOff` and `chosenFolder`; nil leaves the provider list as it is. A providerList destination
    /// (Folder with nothing chosen, Last with nothing stored) is nil too.
    static func destination(
        openTo: LiveTVGlassOpenTo,
        lastLeftOff: LiveTVGlassDestination,
        chosenFolder: LiveTVGlassDestination?
    ) -> LiveTVGlassDestination? {
        let destination: LiveTVGlassDestination?
        switch openTo {
        case .providerList:
            destination = nil
        case .last:
            destination = lastLeftOff
        case .favourites:
            destination = LiveTVGlassDestination(kind: .favourites, sourceID: nil, id: nil)
        case .recent:
            destination = LiveTVGlassDestination(kind: .recent, sourceID: nil, id: nil)
        case .folder:
            destination = chosenFolder
        }
        guard let destination, destination.kind != .providerList else { return nil }
        return destination
    }

    /// Android shouldPreviewInsteadOfPlaying (LiveTvPreviewFirst.kt:15-24), by channel id: whether Select on a live
    /// row starts the preview instead of playing full screen. Off: never. On: a press while the probe runs always
    /// previews; else it previews unless `previewingChannelID` is the pressed channel.
    static func shouldPreviewInsteadOfPlaying(
        previewBeforeFullScreen: Bool,
        previewingChannelID: String?,
        pressedChannelID: String,
        probeRunning: Bool
    ) -> Bool {
        if !previewBeforeFullScreen { return false }
        if probeRunning { return true }
        return previewingChannelID != pressedChannelID
    }
}
