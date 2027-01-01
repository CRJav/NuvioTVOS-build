import Foundation
import Observation
@testable import NuvioTV

/// 2.6 T23: stands in for the recording center. It notes every call and can hold them open; a held call does not hear of a
/// cancelled task, so that it answers late.
@MainActor @Observable final class SportsRecorderFake: SportsRecorder {
    typealias Center = LiveTVGlassRecordingCenter

    var recordableProviderIDs: Set<UUID> = []
    var recordableProfileID: String?
    private(set) var refreshes = 0
    /// `schedule a`, `anyway`, `hour 7`: channels by their name.
    private(set) var calls: [String] = []
    private(set) var programmes: [IPTVProgramme] = []
    private(set) var channels: [IPTVBaseChannel] = []
    private(set) var prompts: [Center.DuplicatePrompt] = []

    /// Nil: scheduled, from the start of the programme until an hour after it.
    var answer: Center.ScheduleAnswer?
    var anywayMessage = Center.Message.scheduled(startEpochMs: 1, endEpochMs: 2)
    var hourMessage = Center.Message.extended(endEpochMs: 9)
    var isHeld = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var isHolding: Bool { !waiting.isEmpty }

    func refresh() { refreshes += 1 }

    func schedule(_ programme: IPTVProgramme, on channel: IPTVBaseChannel) async -> Center.ScheduleAnswer {
        calls.append("schedule \(channel.name)")
        programmes.append(programme)
        channels.append(channel)
        await hold()
        return answer ?? .done(Self.scheduled(programme))
    }

    static func scheduled(_ programme: IPTVProgramme) -> Center.Message {
        func ms(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
        return .scheduled(startEpochMs: ms(programme.start), endEpochMs: ms(programme.end) + 3_600_000)
    }

    func scheduleAnyway(_ prompt: Center.DuplicatePrompt) async -> Center.Message {
        calls.append("anyway")
        prompts.append(prompt)
        await hold()
        return anywayMessage
    }

    func addHour(to recording: LiveTVGlassDvrRecording) async -> Center.Message {
        calls.append("hour \(recording.id)")
        await hold()
        return hourMessage
    }

    func release() {
        isHeld = false
        let waiting = waiting
        self.waiting = []
        for call in waiting { call.resume() }
    }

    private func hold() async {
        if isHeld { await withCheckedContinuation { waiting.append($0) } }
    }
}
