import Combine
import Foundation
import Observation

/// Records for Sports through the center that Live TV uses. Making it reads nothing: the center, and through it the Keychain, is
/// asked first in `refresh()`.
@MainActor @Observable
final class SportsCenterRecorder: SportsRecorder {
    private(set) var recordableProviderIDs: Set<UUID> = []
    private(set) var recordableProfileID: String?

    @ObservationIgnored private let profileID: String
    @ObservationIgnored private var observer: AnyCancellable?

    private var center: LiveTVGlassRecordingCenter { .shared }

    init(profileID: String) { self.profileID = profileID }

    func refresh() {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else {
            if !recordableProviderIDs.isEmpty { recordableProviderIDs = [] }
            return
        }
        center.refreshRecordable(profileID: profileID)
        guard observer == nil else { return readCenter() }
        // `@Published` tells before the center has the new value, and `readCenter` asks the center: so one turn later.
        observer = center.$recordableSourceIDs.receive(on: DispatchQueue.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.readCenter() }
        }
    }

    private func readCenter() {
        let ids = center.recordableSourceIDs.filter { center.canRecord(sourceID: $0, profileID: profileID) }
        if recordableProfileID != center.recordableProfileID { recordableProfileID = center.recordableProfileID }
        if recordableProviderIDs != ids { recordableProviderIDs = ids }
    }

    func schedule(
        _ programme: IPTVProgramme, on channel: IPTVBaseChannel
    ) async -> LiveTVGlassRecordingCenter.ScheduleAnswer {
        await center.scheduleWithExtraHour(programme, on: channel, profileID: profileID)
    }

    func scheduleAnyway(_ prompt: LiveTVGlassRecordingCenter.DuplicatePrompt) async -> LiveTVGlassRecordingCenter.Message {
        await center.scheduleAnyway(prompt, profileID: profileID)
    }

    func addHour(to recording: LiveTVGlassDvrRecording) async -> LiveTVGlassRecordingCenter.Message {
        await center.addExtraHour(to: recording, profileID: profileID)
    }
}
