import Foundation
import Observation
import SportsCore

/// The app's recording center as Sports uses it, for one profile, or a stand-in in tests.
@MainActor protocol SportsRecorder: AnyObject {
    /// The providers the saved login can record, and the profile they were read for. Both observable: the answer to `refresh()`
    /// comes later.
    var recordableProviderIDs: Set<UUID> { get }
    var recordableProfileID: String? { get }
    func refresh()
    /// Until an hour after the programme, as a game can run over.
    func schedule(
        _ programme: IPTVProgramme, on channel: IPTVBaseChannel
    ) async -> LiveTVGlassRecordingCenter.ScheduleAnswer
    /// Without a second check for an overlap.
    func scheduleAnyway(_ prompt: LiveTVGlassRecordingCenter.DuplicatePrompt) async -> LiveTVGlassRecordingCenter.Message
    func addHour(to recording: LiveTVGlassDvrRecording) async -> LiveTVGlassRecordingCenter.Message
}

/// A recording was scheduled. It has the channel and not its name, which the screen shows as the list does.
struct SportsRecordingNotice: Equatable, Sendable {
    /// Its team words tell a score in the channel's name.
    let game: SportsGame
    let channel: IPTVBaseChannel
    let startEpochMs: Int64
    let endEpochMs: Int64
}

/// "Record this game" in the window with the channels of a game. Nothing is scheduled without a press, nor after the window or
/// the viewer ended the search.
@MainActor @Observable
final class SportsGameRecording {
    enum Step: Equatable, Sendable {
        case idle
        case searching
        /// `options` are there to pick from, always more than one.
        case choosing
        /// No channel has the game in its guide.
        case noListing
        case submitting
        /// The channel is recorded at that time already, or that could not be checked.
        case asking(LiveTVGlassRecordingCenter.DuplicatePrompt, channel: IPTVBaseChannel)
        /// A failure, or the new end of the recording that got an hour more.
        case message(LiveTVGlassRecordingCenter.Message)
    }

    let game: SportsGame
    private(set) var step = Step.idle
    /// What the search found, the best first.
    private(set) var options: [SportsChannelOption] = []

    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var isOver = false
    @ObservationIgnored private let channels: SportsChannels
    @ObservationIgnored private let recorder: any SportsRecorder
    /// Closes the window.
    @ObservationIgnored private let scheduled: @MainActor (SportsRecordingNotice) -> Void

    init(
        game: SportsGame, channels: SportsChannels, recorder: any SportsRecorder,
        scheduled: @escaping @MainActor (SportsRecordingNotice) -> Void
    ) {
        self.game = game
        self.channels = channels
        self.recorder = recorder
        self.scheduled = scheduled
    }

    /// Whether the window has the row: the game is still to come, and a provider that is on can record.
    var isOffered: Bool { game.state == .scheduled && !providerIDs.isEmpty }

    private var providerIDs: Set<UUID> {
        // The center is shared: its answer can be that for another profile.
        guard recorder.recordableProfileID == channels.profileID else { return [] }
        return recorder.recordableProviderIDs.intersection(channels.enabledProviderIDs)
    }
}

extension SportsGameRecording: Equatable {
    nonisolated static func == (one: SportsGameRecording, other: SportsGameRecording) -> Bool { one === other }
}

// MARK: - What the viewer does

extension SportsGameRecording {
    /// The row: looks for the channels, and records at once if there is only one.
    func press() {
        guard step == .idle, !isOver, isOffered else { return }
        step = .searching
        search = Task {
            let found = await channels.recordingOptions(for: game, providerIDs: providerIDs)
            guard !Task.isCancelled else { return }
            search = nil
            // Nothing could be read, which says nothing about the guide.
            guard let found else { return step = .idle }
            options = found
            switch found.count {
            case 0: step = .noListing
            case 1: schedule(found[0])
            default: step = .choosing
            }
        }
    }

    func choose(_ option: SportsChannelOption) {
        if step == .choosing { schedule(option) }
    }

    func recordAnyway() {
        guard case .asking(let prompt, let channel) = step else { return }
        submit(channel) { .done(await $0.scheduleAnyway(prompt)) }
    }

    /// An hour more for the recording that runs, instead of a second one.
    func addHour() {
        guard case .asking(let prompt, let channel) = step, prompt.canExtend, let existing = prompt.existing else { return }
        submit(channel) { .done(await $0.addHour(to: existing)) }
    }

    /// Back from the question to the channels, or to the row if there is only one: nothing to pick from.
    func cancelQuestion() {
        guard case .asking = step else { return }
        if options.count > 1 { step = .choosing } else { reset() }
    }

    /// Back to the row. Not out of a question, and not while something is sent.
    func close() {
        switch step {
        case .idle, .submitting, .asking: return
        case .searching, .choosing, .noListing, .message: reset()
        }
    }
}

// MARK: - When it ends

extension SportsGameRecording {
    /// The app goes to the background, or a player comes over the tab.
    func stopSearch() {
        if step == .searching { reset() }
    }

    /// The window was closed. What was sent goes on, but its answer is dropped. The step stays: the window still fades out.
    func stop() {
        isOver = true
        search?.cancel()
        search = nil
    }

    private func reset() {
        search?.cancel()
        search = nil
        options = []
        step = .idle
    }
}

// MARK: - Sending

extension SportsGameRecording {
    private func schedule(_ option: SportsChannelOption) {
        guard let programme = option.programme else { return }
        submit(option.channel) { await $0.schedule(programme, on: option.channel) }
    }

    private func submit(
        _ channel: IPTVBaseChannel,
        _ work: @escaping @MainActor (any SportsRecorder) async -> LiveTVGlassRecordingCenter.ScheduleAnswer
    ) {
        guard !isOver else { return }
        step = .submitting
        Task {
            let answer = await work(recorder)
            guard !isOver else { return }
            switch answer {
            case .duplicate(let prompt): step = .asking(prompt, channel: channel)
            case .done(.scheduled(let start, let end)):
                scheduled(SportsRecordingNotice(game: game, channel: channel, startEpochMs: start, endEpochMs: end))
            case .done(let message): step = .message(message)
            }
        }
    }
}
