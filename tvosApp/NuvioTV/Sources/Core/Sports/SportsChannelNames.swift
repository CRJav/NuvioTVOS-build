import SportsCore

/// The names of channels as Sports shows them: as the player does, but without a score while scores are hidden. Made in the
/// `body` of a view, so that it changes with the setting.
struct SportsChannelNames {
    /// The game the name is shown for, if there is one.
    let game: SportsGame?
    /// Not lifted by the final score of one game: a name can hold another's.
    let hidesScores: Bool
    /// The channel's name as the player shows it.
    let displayed: (IPTVBaseChannel) -> String

    init(game: SportsGame?, visibility: SportsScoreVisibility, displayed: @escaping (IPTVBaseChannel) -> String) {
        self.game = game
        hidesScores = !visibility.showsAllScores
        self.displayed = displayed
    }

    func name(of channel: IPTVBaseChannel) -> String {
        let name = displayed(channel)
        guard hidesScores else { return name }
        let cleaned = SportsNameScores.removed(from: name, game: game)
        return cleaned.isEmpty ? channel.sourceName : cleaned
    }

    /// The letters in the place of a logo, which are the first of the name.
    func initials(of channel: IPTVBaseChannel) -> String {
        let name = name(of: channel)
        return name == displayed(channel) ? channel.logoText : String(name.prefix(3)).uppercased()
    }

    /// The question with the title of the recording that is there already, which a channel's name can be too. Only to show.
    func question(_ prompt: LiveTVGlassRecordingCenter.DuplicatePrompt) -> LiveTVGlassRecordingCenter.DuplicatePrompt {
        guard hidesScores, let existing = prompt.existing, let title = existing.title else { return prompt }
        let cleaned = SportsNameScores.removed(from: title, game: game)
        guard cleaned != title else { return prompt }
        return LiveTVGlassRecordingCenter.DuplicatePrompt(
            request: prompt.request,
            existing: LiveTVGlassDvrRecording(
                id: existing.id, channelId: existing.channelId, startEpochMs: existing.startEpochMs, endEpochMs: existing.endEpochMs,
                status: existing.status, title: cleaned, subTitle: existing.subTitle, description: existing.description,
                fileUrl: existing.fileUrl, filePath: existing.filePath, programmeEndEpochMs: existing.programmeEndEpochMs
            ),
            checkError: prompt.checkError, canExtend: prompt.canExtend
        )
    }
}
