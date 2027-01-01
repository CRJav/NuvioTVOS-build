import Combine
import Foundation
import SwiftUI

// Android's record flows on tvOS (2.4 T8): `LiveTvRecordingViewModel`'s record paths and dialogs
// (`A/ui/screens/livetv/LiveTvRecording.kt` at f017f4c63, `:45-95,190-329,343-368,394-402,452-635`), the repository's
// prepareRecord / prepareProgrammeRecord / checkOverlap / schedule / recordSeries / extendRecording / resolveChannelId
// (`A/livetv/data/dvr/LiveTvDvrRepository.kt:245-300,436-458`) and the request builders
// (`C/DispatcharrDvrModels.kt:182-270`). Nothing opens, is fetched or is written while the profile's Live TV switch is
// off. Never logs a login field, token or stream URL.
//
// T9's contract (mounting): `LiveTVGlassRecordingHost` draws the record menu (with its own duplicate question) and the
// programme flow's duplicate question from `LiveTVGlassRecordingCenter.shared`. The programme dialog
// (`LiveTVGlassReminders.swift`) calls `open(.programme, ...)` when it opens and `closeProgramme()` when it closes, puts
// `LiveTVGlassProgrammeRecordRows` in its "Record rows" slot, and hides itself while `centre.programme?.duplicate != nil`
// (Android draws the duplicate question in place of the programme dialog, `:582-592`). With the switch off,
// `centre.programme` stays nil: the programme dialog shows no record rows. The rows focus their first row on appear.

@MainActor
final class LiveTVGlassRecordingCenter: ObservableObject {
    static let shared = LiveTVGlassRecordingCenter()

    /// `recordMenu`: the channel menu's / player's "Start Recording ›" with the programme on now (or nil).
    /// `programme`: the guide's programme dialog on a future programme.
    enum Flow: Sendable {
        case recordMenu
        case programme
    }

    /// Android `LiveTvDvrMessage` (`:45-55`) without `RefreshStarted` (Settings' refresh line, T7).
    enum Message: Equatable, Sendable {
        case scheduled(startEpochMs: Int64, endEpochMs: Int64)
        case failed(LiveTVGlassDvrError)
        /// "Record series" saved; Dispatcharr scheduled this many from the guide it has now.
        case seriesSaved(scheduledCount: Int)
        /// "Add 1 hour to that recording" done: the running recording now ends here.
        case extended(endEpochMs: Int64)
    }

    /// Android `LiveTvDuplicatePrompt` (`:63-69`): a request held back because Dispatcharr already has `existing` on the
    /// same channel at an overlapping time, or because its list could not be read (`checkError`). Exactly one is set.
    struct DuplicatePrompt: Equatable, Sendable {
        let request: LiveTVGlassDvrScheduleRequest
        let existing: LiveTVGlassDvrRecording?
        var checkError: LiveTVGlassDvrError? = nil
        /// Whether "+1 h" is offered on `existing` (`canAddExtraHour`), computed once when the prompt is built.
        var canExtend: Bool = false
    }

    /// Android `takeIf` keys: a result lands only on the same channel (record menu) or programme (programme flow).
    struct FlowKey: Equatable, Sendable {
        let channelID: String
        let programme: IPTVProgramme?
    }

    /// Android `LiveTvRecordMenuState` (`:75-81`). `current` is what is on now, for "This program" and "Until program ends".
    struct RecordMenuState: Equatable {
        let channel: IPTVBaseChannel
        let current: IPTVProgramme?
        let profileID: String
        let sourceKind: IPTVSource.Kind
        var submitting = false
        var message: Message?
        var duplicate: DuplicatePrompt?
    }

    /// Android `LiveTvProgrammeRecordState` (`:87-95`) plus `canRecord` (Android `LiveTvRecordingUiState.canRecord`),
    /// read once when it opens. No reminder fields: "Remind me" stays in `LiveTVGlassReminders.swift`.
    struct ProgrammeState: Equatable {
        let channel: IPTVBaseChannel
        let programme: IPTVProgramme
        let profileID: String
        let canRecord: Bool
        let sourceKind: IPTVSource.Kind?
        var submitting = false
        var message: Message?
        var duplicate: DuplicatePrompt?
    }

    @Published private(set) var recordMenu: RecordMenuState?
    @Published private(set) var programme: ProgrammeState?

    /// Android `locallyExtendedRecordingIds`: extended in this app run (the store keeps the persisted ones).
    private var locallyExtendedIds = Set<Int64>()
    /// Recordings with an extend call in flight, so a second "+1 h" during the first adds no second hour.
    private var extendingIds = Set<Int64>()
    /// Moved on by every open and close, so a gate read that finishes late opens nothing.
    private var recordMenuOpenGeneration = 0
    private var programmeOpenGeneration = 0

    /// Android `LiveTvRecordingUiState.recordableProviderIds` (2.4 T9): the sources the saved login can record, read for
    /// `recordableProfileID`. Empty without a login or with the switch off (nothing is read then).
    @Published private(set) var recordableSourceIDs = Set<UUID>()
    private(set) var recordableProfileID: String?
    /// Moved on by every refresh, so a read that finishes late lands nothing.
    private var recordableGeneration = 0
    private var loginObserver: AnyCancellable?

    private static let noChannelNumberReason = "This channel has no Dispatcharr channel number"
    private static let extraHourTakenReason = "This recording already has its extra hour"

    private init() {
        loginObserver = NotificationCenter.default.publisher(for: .liveTVGlassDvrLoginDidChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let profileID = self.recordableProfileID else { return }
                    self.refreshRecordable(profileID: profileID)
                }
            }
    }

    // MARK: - Recordable sources (Android `observeRecordableProviderIds`, `canRecord`)

    /// Re-reads which of the profile's sources the saved login can record (Android `observeRecordableProviderIds`),
    /// off main. Switch off or no login: the set empties and nothing is read.
    func refreshRecordable(profileID: String) {
        recordableGeneration += 1
        let generation = recordableGeneration
        recordableProfileID = profileID
        // 2.4 T14 (R1-12): the switch first; the login singleton (a Keychain read) only with the switch on.
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else {
            if !recordableSourceIDs.isEmpty { recordableSourceIDs = [] }
            return
        }
        let login = LiveTVGlassDvrLoginCenter.shared.login
        guard login != nil else {
            if !recordableSourceIDs.isEmpty { recordableSourceIDs = [] }
            return
        }
        Task { @MainActor in
            let ids = await Task.detached(priority: .utility) {
                let sources = (try? IPTVSourceStore().load(profileID: profileID)) ?? []
                return LiveTVGlassDvrLoginCenter.recordableProviderIDs(profileID: profileID, sources: sources, login: login)
            }.value
            guard generation == self.recordableGeneration else { return }
            // 2.4 T14 (R1-12): switched off while the sources were read: publish nothing but the empty set.
            let published = LiveTVGlassSwitch.isOn(profileID: profileID) ? ids : []
            if self.recordableSourceIDs != published { self.recordableSourceIDs = published }
        }
    }

    /// Android `LiveTvRecordingUiState.canRecord(channel)`: switch on, a saved login, the set read for this profile and
    /// the source in it. The open still re-checks the gate (`open`).
    func canRecord(sourceID: UUID, profileID: String) -> Bool {
        guard LiveTVGlassSwitch.isOn(profileID: profileID),
              LiveTVGlassDvrLoginCenter.shared.login != nil,
              recordableProfileID == profileID else { return false }
        return recordableSourceIDs.contains(sourceID)
    }

    // MARK: - Open and close (Android `:169-188,247-253`)

    /// The one entry: gates (switch on, a saved login, the channel's provider on the login's Dispatcharr, read off
    /// main as Settings does), then opens. Not recordable: the record menu does not open; the programme state opens
    /// with `canRecord = false`. `programme` is the one on now (or nil) for `.recordMenu`, the guide's future
    /// programme for `.programme` (nil there opens nothing).
    func open(_ flow: Flow, channel: IPTVBaseChannel, programme: IPTVProgramme?, profileID: String) {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
        if flow == .programme, programme == nil { return }
        let generation: Int
        switch flow {
        case .recordMenu:
            recordMenuOpenGeneration += 1
            generation = recordMenuOpenGeneration
        case .programme:
            programmeOpenGeneration += 1
            generation = programmeOpenGeneration
        }
        let login = LiveTVGlassDvrLoginCenter.shared.login
        let sourceID = channel.sourceID
        Task { @MainActor in
            let gate = await Task.detached(priority: .userInitiated) {
                Self.readGate(profileID: profileID, sourceID: sourceID, login: login)
            }.value
            guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return }
            switch flow {
            case .recordMenu:
                guard generation == self.recordMenuOpenGeneration, gate.recordable, let kind = gate.kind else { return }
                self.recordMenu = RecordMenuState(channel: channel, current: programme, profileID: profileID, sourceKind: kind)
            case .programme:
                guard generation == self.programmeOpenGeneration, let programme else { return }
                self.programme = ProgrammeState(
                    channel: channel,
                    programme: programme,
                    profileID: profileID,
                    canRecord: gate.recordable && gate.kind != nil,
                    sourceKind: gate.kind
                )
            }
        }
    }

    func closeRecordMenu() {
        recordMenuOpenGeneration += 1
        recordMenu = nil
    }

    func closeProgramme() {
        programmeOpenGeneration += 1
        programme = nil
    }

    /// Android `observeRecordableProviderIds` for one channel: its source, the saved login, `LiveTVGlassDvrGate`.
    /// Reads the source store and the lineup cache: call off main. No login: nothing is read.
    private nonisolated static func readGate(
        profileID: String,
        sourceID: UUID,
        login: LiveTVGlassDvrLogin?
    ) -> (recordable: Bool, kind: IPTVSource.Kind?) {
        guard login != nil else { return (false, nil) }
        let sources = ((try? IPTVSourceStore().load(profileID: profileID)) ?? []).filter { $0.id == sourceID }
        let ids = LiveTVGlassDvrLoginCenter.recordableProviderIDs(profileID: profileID, sources: sources, login: login)
        return (ids.contains(sourceID), sources.first?.kind)
    }

    // MARK: - Record menu (Android `:190-241`)

    /// Android `record` (`:190-204`): one "Start Recording ›" choice. Ignored while submitting or asking.
    func record(_ option: DvrRecordOption) {
        guard let menu = recordMenu, menu.duplicate == nil else { return }
        start(\.recordMenu, clearDuplicate: false) { center, state in
            let now = Self.nowEpochMs()
            switch await center.prepareRecord(state, option: option, nowEpochMs: now) {
            case .failure(let error): return .done(.failed(error))
            case .success(let request): return await center.scheduleUnlessDuplicate(request, nowEpochMs: now, profileID: state.profileID)
            }
        }
    }

    // MARK: - Programme (Android `:255-329`)

    /// Android `recordProgramme` (`:256-271`): "Record this program", or "This program + 1 h" with `plusOneHour`.
    func recordProgramme(plusOneHour: Bool) {
        guard let pending = programme, pending.duplicate == nil, pending.canRecord else { return }
        start(\.programme, clearDuplicate: false) { center, state in
            let now = Self.nowEpochMs()
            let extra = plusOneHour ? LiveTVGlassDvr.programmeExtraMs : 0
            switch await center.prepareProgrammeRecord(state, nowEpochMs: now, extraEndMs: extra) {
            case .failure(let error): return .done(.failed(error))
            case .success(let request): return await center.scheduleUnlessDuplicate(request, nowEpochMs: now, profileID: state.profileID)
            }
        }
    }

    /// Android `recordSeries` (`:311-329`): a Dispatcharr series rule for this programme's title on this channel.
    func recordSeries() {
        guard let pending = programme, pending.canRecord else { return }
        start(\.programme, clearDuplicate: false) { center, state in
            switch await center.recordSeries(state) {
            case .success(let count): return .done(.seriesSaved(scheduledCount: count))
            case .failure(let error): return .done(.failed(error))
            }
        }
    }

    // MARK: - Duplicate question (Android `:206-241,273-308`)

    /// "Record anyway": sends the held request unchanged, with no second check.
    func confirmDuplicate(_ flow: Flow) {
        switch flow {
        case .recordMenu:
            guard let prompt = recordMenu?.duplicate else { return }
            start(\.recordMenu, clearDuplicate: true) { center, state in
                .done(await center.schedule(prompt.request, profileID: state.profileID))
            }
        case .programme:
            guard let prompt = programme?.duplicate else { return }
            start(\.programme, clearDuplicate: true) { center, state in
                .done(await center.schedule(prompt.request, profileID: state.profileID))
            }
        }
    }

    /// "Cancel": nothing is scheduled; the record menu (or programme dialog) comes back.
    func cancelDuplicate(_ flow: Flow) {
        switch flow {
        case .recordMenu: recordMenu?.duplicate = nil
        case .programme: programme?.duplicate = nil
        }
    }

    /// "Add 1 hour to that recording": an hour on the running recording instead of a second one.
    func extendDuplicate(_ flow: Flow) {
        switch flow {
        case .recordMenu:
            guard let existing = recordMenu?.duplicate?.existing, canAddExtraHour(existing) else { return }
            start(\.recordMenu, clearDuplicate: true) { center, state in
                .done(Self.extendMessage(await center.extendRecording(existing.id, profileID: state.profileID)))
            }
        case .programme:
            guard let existing = programme?.duplicate?.existing, canAddExtraHour(existing) else { return }
            start(\.programme, clearDuplicate: true) { center, state in
                .done(Self.extendMessage(await center.extendRecording(existing.id, profileID: state.profileID)))
            }
        }
    }

    // MARK: - Extra hour (Android repository `:436-458`; also the Recordings screen's "+1 h", T10)

    /// Android `canAddExtraHour` (`:458`): against this run's extended ids and the device's stored set. No network.
    func canAddExtraHour(_ recording: LiveTVGlassDvrRecording) -> Bool {
        recording.canAddExtraHour(locallyExtended: knownExtendedIds())
    }

    /// Android `extendRecording` (`:442-455`): 60 minutes on running recording `id`, once only; returns its new end.
    /// Success marks it here and in `LiveTVGlassDvrExtendedRecordings`. Switch off: no call, no write.
    func extendRecording(_ id: Int64, profileID: String?) async -> Result<Int64, LiveTVGlassDvrError> {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return .failure(.switchOff) }
        guard !extendingIds.contains(id), !knownExtendedIds().contains(id) else {
            return .failure(.rejected(reason: Self.extraHourTakenReason))
        }
        extendingIds.insert(id)
        defer { extendingIds.remove(id) }
        let minutes = Int(LiveTVGlassDvr.programmeExtraMs / Self.minuteMs)
        let result = await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) {
            await $0.extendRecording(id, extraMinutes: minutes)
        }
        if case .success = result {
            locallyExtendedIds.insert(id)
            LiveTVGlassDvrExtendedRecordings.recordExtended(id, nowEpochMs: Self.nowEpochMs(), profileID: profileID)
        }
        return result
    }

    private func knownExtendedIds() -> Set<Int64> {
        locallyExtendedIds.union(LiveTVGlassDvrExtendedRecordings.extendedIds(nowEpochMs: Self.nowEpochMs()))
    }

    // MARK: - Running one press

    /// Android `ScheduleOutcome` (`:342-345`), carrying the finished message.
    private enum ScheduleOutcome {
        case done(Message)
        case duplicate(DuplicatePrompt)
    }

    /// Marks the flow submitting (dropping the prompt when `clearDuplicate`), runs `work`, then applies its outcome only
    /// when the flow still shows the same channel / programme (Android `takeIf`); otherwise the result is dropped.
    /// A press while submitting, or with the switch off, does nothing.
    private func start<State: LiveTVGlassRecordingFlowState>(
        _ path: ReferenceWritableKeyPath<LiveTVGlassRecordingCenter, State?>,
        clearDuplicate: Bool,
        _ work: @escaping @MainActor (LiveTVGlassRecordingCenter, State) async -> ScheduleOutcome
    ) {
        guard var state = self[keyPath: path], !state.submitting, LiveTVGlassSwitch.isOn(profileID: state.profileID) else { return }
        let key = state.flowKey
        if clearDuplicate { state.duplicate = nil }
        state.submitting = true
        state.message = nil
        self[keyPath: path] = state
        let sent = state
        Task { @MainActor in
            let outcome = await work(self, sent)
            guard var current = self[keyPath: path], current.flowKey == key else { return }
            current.submitting = false
            switch outcome {
            case .done(let message): current.message = message
            case .duplicate(let prompt): current.duplicate = prompt
            }
            self[keyPath: path] = current
        }
    }

    /// Android `scheduleUnlessDuplicate` + `checkOverlap` (`:351-358`; repository `:276-277`): a fresh list each press;
    /// an overlap, or a list that could not be read, holds the request for the question.
    private func scheduleUnlessDuplicate(
        _ request: LiveTVGlassDvrScheduleRequest,
        nowEpochMs: Int64,
        profileID: String
    ) async -> ScheduleOutcome {
        switch await LiveTVGlassDvrLoginCenter.shared.listRecordings(profileID: profileID) {
        case .failure(let error):
            return .duplicate(DuplicatePrompt(request: request, existing: nil, checkError: error))
        case .success(let list):
            if let existing = LiveTVGlassDvr.findOverlapping(list, request: request, nowEpochMs: nowEpochMs) {
                return .duplicate(DuplicatePrompt(request: request, existing: existing, canExtend: canAddExtraHour(existing)))
            }
            return .done(await schedule(request, profileID: profileID))
        }
    }

    /// Android `schedule` (`:279-280`) and `toMessage` (`:394-397`).
    private func schedule(_ request: LiveTVGlassDvrScheduleRequest, profileID: String) async -> Message {
        let result = await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) { await $0.scheduleRecording(request) }
        switch result {
        case .success(let recording): return .scheduled(startEpochMs: recording.startEpochMs, endEpochMs: recording.endEpochMs)
        case .failure(let error): return .failed(error)
        }
    }

    /// Android `toExtendMessage` (`:399-402`).
    private static func extendMessage(_ result: Result<Int64, LiveTVGlassDvrError>) -> Message {
        switch result {
        case .success(let end): return .extended(endEpochMs: end)
        case .failure(let error): return .failed(error)
        }
    }

    // MARK: - Repository (Android `:245-300,436-447`)

    /// Android `prepareRecord` (`:245-253`): the request only.
    private func prepareRecord(
        _ state: RecordMenuState,
        option: DvrRecordOption,
        nowEpochMs: Int64
    ) async -> Result<LiveTVGlassDvrScheduleRequest, LiveTVGlassDvrError> {
        let channelId: Int64
        switch await resolveChannelId(state.channel, kind: state.sourceKind, profileID: state.profileID) {
        case .failure(let error): return .failure(error)
        case .success(let id): channelId = id
        }
        guard let request = Self.buildDvrRecordRequest(
            option: option,
            channelId: channelId,
            nowEpochMs: nowEpochMs,
            current: state.current.map(Self.programmeInfo)
        ) else { return .failure(.rejected(reason: "No programme on now")) }
        return .success(request)
    }

    /// Android `prepareProgrammeRecord` (`:256-270`): the request only.
    private func prepareProgrammeRecord(
        _ state: ProgrammeState,
        nowEpochMs: Int64,
        extraEndMs: Int64
    ) async -> Result<LiveTVGlassDvrScheduleRequest, LiveTVGlassDvrError> {
        guard let kind = state.sourceKind else { return .failure(.rejected(reason: Self.noChannelNumberReason)) }
        let channelId: Int64
        switch await resolveChannelId(state.channel, kind: kind, profileID: state.profileID) {
        case .failure(let error): return .failure(error)
        case .success(let id): channelId = id
        }
        guard let request = Self.buildDvrProgrammeRequest(
            channelId: channelId,
            programme: Self.programmeInfo(state.programme),
            nowEpochMs: nowEpochMs,
            extraEndMs: extraEndMs
        ) else { return .failure(.rejected(reason: "This programme has already ended")) }
        return .success(request)
    }

    /// Android `recordSeries` (`:288-300`): refused before any write without a title or a guide id on Dispatcharr.
    private func recordSeries(_ state: ProgrammeState) async -> Result<Int, LiveTVGlassDvrError> {
        let title = LiveTVGlassDvr.trimmed(state.programme.title)
        guard !title.isEmpty else { return .failure(.rejected(reason: "This programme has no title in the guide")) }
        guard let kind = state.sourceKind else { return .failure(.rejected(reason: Self.noChannelNumberReason)) }
        let channelId: Int64
        switch await resolveChannelId(state.channel, kind: kind, profileID: state.profileID) {
        case .failure(let error): return .failure(error)
        case .success(let id): channelId = id
        }
        let center = LiveTVGlassDvrLoginCenter.shared
        let tvgId: String?
        switch await center.withClient(profileID: state.profileID, { await $0.channelTvgId(channelId) }) {
        case .failure(let error): return .failure(error)
        case .success(let value): tvgId = value
        }
        guard let tvgId else {
            return .failure(.rejected(reason: "This channel has no guide id on Dispatcharr, so a series rule can't be limited to it"))
        }
        let rule = LiveTVGlassDvrSeriesRuleRequest(channelId: channelId, tvgId: tvgId, title: title)
        return await center.withClient(profileID: state.profileID) { await $0.addSeriesRule(rule) }
    }

    /// Android `resolveChannelId` (`:436-450`): Xtream = the stream id in the URL (no network); M3U = the uuid in the
    /// stream URL, asked of the login's Dispatcharr; anything else is refused. Sports asks it too.
    func resolveChannelId(
        _ channel: IPTVBaseChannel,
        kind: IPTVSource.Kind,
        profileID: String
    ) async -> Result<Int64, LiveTVGlassDvrError> {
        switch kind {
        case .xtream:
            guard let id = Self.xtreamChannelId(streamURL: channel.streamURL) else {
                return .failure(.rejected(reason: Self.noChannelNumberReason))
            }
            return .success(id)
        case .m3u:
            guard let uuid = Self.m3uChannelUuid(streamURL: channel.streamURL) else {
                return .failure(.rejected(reason: Self.noChannelNumberReason))
            }
            return await LiveTVGlassDvrLoginCenter.shared.withClient(profileID: profileID) { await $0.channelIdForUuid(uuid) }
        case .stalker, .addon:
            return .failure(.rejected(reason: Self.noChannelNumberReason))
        }
    }
}

// MARK: - For a caller with its own state (Sports' "Record this game", 2.6 T23)

/// These leave `recordMenu` and `programme` alone: `LiveTVGlassRecordingHost` would draw the caller's question in Live TV.
extension LiveTVGlassRecordingCenter {
    enum ScheduleAnswer: Equatable, Sendable {
        case done(Message)
        case duplicate(DuplicatePrompt)
    }

    /// "This program + 1 h" on a programme to come, with the gate `open` reads.
    func scheduleWithExtraHour(
        _ programme: IPTVProgramme, on channel: IPTVBaseChannel, profileID: String
    ) async -> ScheduleAnswer {
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return .done(.failed(.switchOff)) }
        let login = LiveTVGlassDvrLoginCenter.shared.login
        let sourceID = channel.sourceID
        let gate = await Task.detached(priority: .userInitiated) {
            Self.readGate(profileID: profileID, sourceID: sourceID, login: login)
        }.value
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else { return .done(.failed(.switchOff)) }
        guard gate.recordable, let kind = gate.kind else {
            return .done(.failed(.rejected(reason: Self.noChannelNumberReason)))
        }
        let state = ProgrammeState(channel: channel, programme: programme, profileID: profileID, canRecord: true, sourceKind: kind)
        let now = Self.nowEpochMs()
        switch await prepareProgrammeRecord(state, nowEpochMs: now, extraEndMs: LiveTVGlassDvr.programmeExtraMs) {
        case .failure(let error): return .done(.failed(error))
        case .success(let request):
            switch await scheduleUnlessDuplicate(request, nowEpochMs: now, profileID: profileID) {
            case .done(let message): return .done(message)
            case .duplicate(let prompt): return .duplicate(prompt)
            }
        }
    }

    /// "Record anyway": the held request unchanged, with no second check.
    func scheduleAnyway(_ prompt: DuplicatePrompt, profileID: String) async -> Message {
        await schedule(prompt.request, profileID: profileID)
    }

    /// "Add 1 hour to that recording".
    func addExtraHour(to existing: LiveTVGlassDvrRecording, profileID: String) async -> Message {
        guard canAddExtraHour(existing) else { return .failed(.rejected(reason: Self.extraHourTakenReason)) }
        return Self.extendMessage(await extendRecording(existing.id, profileID: profileID))
    }
}

/// What `LiveTVGlassRecordingCenter.start` needs of either flow's state.
fileprivate protocol LiveTVGlassRecordingFlowState {
    var profileID: String { get }
    var flowKey: LiveTVGlassRecordingCenter.FlowKey { get }
    var submitting: Bool { get set }
    var message: LiveTVGlassRecordingCenter.Message? { get set }
    var duplicate: LiveTVGlassRecordingCenter.DuplicatePrompt? { get set }
}

extension LiveTVGlassRecordingCenter.RecordMenuState: LiveTVGlassRecordingFlowState {
    fileprivate var flowKey: LiveTVGlassRecordingCenter.FlowKey { .init(channelID: channel.id, programme: nil) }
}

extension LiveTVGlassRecordingCenter.ProgrammeState: LiveTVGlassRecordingFlowState {
    fileprivate var flowKey: LiveTVGlassRecordingCenter.FlowKey { .init(channelID: channel.id, programme: programme) }
}

// MARK: - Pure builders (Android `C/DispatcharrDvrModels.kt:182-270`)

extension LiveTVGlassRecordingCenter {
    /// Android `DvrRecordOption` (`:183`): the "Start Recording ›" choices.
    enum DvrRecordOption: CaseIterable, Sendable {
        case thisProgram, next30Min, next1H, next2H, untilProgramEnds, thisProgramPlus1H
    }

    nonisolated static let minuteMs: Int64 = 60_000

    /// Android `buildDvrRecordRequest` (`:233-254`): nil when "This program", "+ 1 h" or "Until program ends" has no
    /// programme on now (absent, or already ended).
    nonisolated static func buildDvrRecordRequest(
        option: DvrRecordOption,
        channelId: Int64,
        nowEpochMs: Int64,
        current: LiveTVGlassDvrProgrammeInfo?
    ) -> LiveTVGlassDvrScheduleRequest? {
        let currentOnNow = current.flatMap { $0.stopEpochMs > nowEpochMs ? $0 : nil }
        switch option {
        case .thisProgram:
            return currentOnNow.map { LiveTVGlassDvrScheduleRequest(channelId: channelId, startEpochMs: $0.startEpochMs, endEpochMs: $0.stopEpochMs, programme: $0) }
        case .untilProgramEnds:
            return currentOnNow.map { LiveTVGlassDvrScheduleRequest(channelId: channelId, startEpochMs: nowEpochMs, endEpochMs: $0.stopEpochMs, programme: nil) }
        case .thisProgramPlus1H:
            return currentOnNow.map {
                LiveTVGlassDvrScheduleRequest(
                    channelId: channelId,
                    startEpochMs: $0.startEpochMs,
                    endEpochMs: $0.stopEpochMs + LiveTVGlassDvr.programmeExtraMs,
                    programme: $0
                )
            }
        case .next30Min:
            return LiveTVGlassDvrScheduleRequest(channelId: channelId, startEpochMs: nowEpochMs, endEpochMs: nowEpochMs + 30 * minuteMs, programme: nil)
        case .next1H:
            return LiveTVGlassDvrScheduleRequest(channelId: channelId, startEpochMs: nowEpochMs, endEpochMs: nowEpochMs + 60 * minuteMs, programme: nil)
        case .next2H:
            return LiveTVGlassDvrScheduleRequest(channelId: channelId, startEpochMs: nowEpochMs, endEpochMs: nowEpochMs + 120 * minuteMs, programme: nil)
        }
    }

    /// Android `buildDvrProgrammeRequest` (`:261-270`): the programme's own times, the end moved by `extraEndMs` (never
    /// back); nil once it has ended. The metadata keeps the guide's times.
    nonisolated static func buildDvrProgrammeRequest(
        channelId: Int64,
        programme: LiveTVGlassDvrProgrammeInfo,
        nowEpochMs: Int64,
        extraEndMs: Int64 = 0
    ) -> LiveTVGlassDvrScheduleRequest? {
        guard programme.stopEpochMs > nowEpochMs else { return nil }
        return LiveTVGlassDvrScheduleRequest(
            channelId: channelId,
            startEpochMs: programme.startEpochMs,
            endEpochMs: programme.stopEpochMs + max(extraEndMs, 0),
            programme: programme
        )
    }

    /// Android `toDvrProgramme`: tvOS programmes have only title and times; Android sends `tvgId` nil too.
    nonisolated static func programmeInfo(_ programme: IPTVProgramme) -> LiveTVGlassDvrProgrammeInfo {
        LiveTVGlassDvrProgrammeInfo(
            title: programme.title,
            subTitle: nil,
            description: nil,
            startEpochMs: epochMs(programme.start),
            stopEpochMs: epochMs(programme.end),
            tvgId: nil
        )
    }

    /// An Xtream live URL is `/live/<user>/<pass>/<numeric id>.<ext>` (`IPTVXtreamClient.liveURL`): its last path
    /// component without the extension is the `stream_id`, which is the Dispatcharr channel id.
    nonisolated static func xtreamChannelId(streamURL: URL?) -> Int64? {
        guard let streamURL else { return nil }
        return LiveTVGlassDvr.channelId(fromStreamId: streamURL.deletingPathExtension().lastPathComponent)
    }

    /// An M3U channel's Dispatcharr uuid from its `/proxy/ts/stream/<uuid>` URL, or nil.
    nonisolated static func m3uChannelUuid(streamURL: URL?) -> String? {
        guard let streamURL else { return nil }
        return LiveTVGlassDvr.channelUuid(fromStreamURL: streamURL.absoluteString)
    }

    nonisolated static func epochMs(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    nonisolated static func nowEpochMs() -> Int64 {
        epochMs(Date())
    }
}

// MARK: - Host

/// Draws the record menu (or its duplicate question) and the programme flow's duplicate question from the centre.
/// T9 mounts it; layout is the mounting site's.
struct LiveTVGlassRecordingHost: View {
    @ObservedObject var centre: LiveTVGlassRecordingCenter = .shared

    var body: some View {
        if centre.recordMenu != nil {
            LiveTVGlassRecordMenuDialog(centre: centre)
        } else if let state = centre.programme, let prompt = state.duplicate {
            LiveTVGlassDuplicateRecordingDialog(
                prompt: prompt,
                channelName: state.channel.name,
                onRecordAnyway: { centre.confirmDuplicate(.programme) },
                onCancel: { centre.cancelDuplicate(.programme) },
                onExtend: { centre.extendDuplicate(.programme) }
            )
        }
    }
}

// MARK: - Record menu (Android `LiveTvRecordMenuDialog`, `:452-512`)

/// "Start Recording ›": This program / + 1 h / Next 30 min / 1 h / 2 h / Until program ends. Stays open after a choice
/// so the result line is read; Back closes it. The duplicate question replaces it while one is asked.
struct LiveTVGlassRecordMenuDialog: View {
    @ObservedObject var centre: LiveTVGlassRecordingCenter

    private typealias T = LiveTVGlassTokens
    private typealias Option = LiveTVGlassRecordingCenter.DvrRecordOption

    @FocusState private var focusedRow: Int?

    var body: some View {
        if let state = centre.recordMenu {
            if let duplicate = state.duplicate {
                LiveTVGlassDuplicateRecordingDialog(
                    prompt: duplicate,
                    channelName: state.channel.name,
                    onRecordAnyway: { centre.confirmDuplicate(.recordMenu) },
                    onCancel: { centre.cancelDuplicate(.recordMenu) },
                    onExtend: { centre.extendDuplicate(.recordMenu) }
                )
            } else {
                menu(state)
            }
        }
    }

    private func menu(_ state: LiveTVGlassRecordingCenter.RecordMenuState) -> some View {
        let current = state.current.flatMap { $0.end > Date() ? $0 : nil }
        let firstFixed = current == nil ? 0 : 2
        return LiveTVGlassRecordingDialogShell(
            title: L10n.format("livetv_record_dialog_title", fallback: "Record · %1$s", state.channel.name),
            subtitle: nil
        ) {
            if let current {
                let title = current.title.trimmingCharacters(in: .whitespacesAndNewlines)
                row(
                    title.isEmpty
                        ? L10n.string("livetv_record_this_program", fallback: "This program")
                        : L10n.format("livetv_record_this_program_named", fallback: "This program: %1$s", title),
                    index: 0,
                    option: .thisProgram
                )
                row(L10n.string("livetv_record_this_program_plus_1h", fallback: "This program + 1 h"), index: 1, option: .thisProgramPlus1H)
            }
            row(L10n.string("livetv_record_next_30", fallback: "Next 30 min"), index: firstFixed, option: .next30Min)
            row(L10n.string("livetv_record_next_1h", fallback: "Next 1 h"), index: firstFixed + 1, option: .next1H)
            row(L10n.string("livetv_record_next_2h", fallback: "Next 2 h"), index: firstFixed + 2, option: .next2H)
            if current != nil {
                row(L10n.string("livetv_record_until_end", fallback: "Until program ends"), index: firstFixed + 3, option: .untilProgramEnds)
            } else {
                LiveTVGlassRecordingInfoLine(
                    text: L10n.string(
                        "livetv_record_no_programme",
                        fallback: "No guide data for what is on now, so only the fixed lengths can be recorded."
                    )
                )
            }
            if state.submitting {
                LiveTVGlassRecordingInfoLine(text: L10n.string("livetv_record_scheduling", fallback: "Scheduling on Dispatcharr…"))
            }
            LiveTVGlassDvrMessageLine(message: state.message)
        }
        .onAppear { DispatchQueue.main.async { focusedRow = 0 } }
        .onExitCommand { centre.closeRecordMenu() }
    }

    /// A press while submitting is ignored by the centre (C0014: no `.disabled`, focus stays).
    private func row(_ text: String, index: Int, option: Option) -> some View {
        Button {
            centre.record(option)
        } label: {
            LiveTVGlassMenuRowLabel(text: text, color: nil, trailing: nil)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: index)
    }
}

// MARK: - Duplicate question (Android `LiveTvDuplicateRecordingDialog`, `:514-566`)

/// "This channel is already being recorded at this time" naming the existing recording, or "Could not check for an
/// existing recording" with the error; then Cancel (first and focused, so a quick second Select makes no second
/// recording), "Add 1 hour to that recording" when it can extend, "Record anyway". Back cancels.
struct LiveTVGlassDuplicateRecordingDialog: View {
    let prompt: LiveTVGlassRecordingCenter.DuplicatePrompt
    let channelName: String
    let onRecordAnyway: () -> Void
    let onCancel: () -> Void
    /// The extend row shows only when this is set and `prompt.canExtend`.
    var onExtend: (() -> Void)? = nil

    private typealias T = LiveTVGlassTokens

    @FocusState private var cancelFocused: Bool

    var body: some View {
        let now = LiveTVGlassRecordingCenter.nowEpochMs()
        LiveTVGlassRecordingDialogShell(
            title: prompt.existing != nil
                ? L10n.string("livetv_record_duplicate_title", fallback: "This channel is already being recorded at this time")
                : L10n.string("livetv_record_duplicate_check_failed", fallback: "Could not check for an existing recording"),
            subtitle: channelName
        ) {
            if let existing = prompt.existing {
                let title = existing.title.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                LiveTVGlassRecordingInfoLine(
                    text: L10n.format(
                        "livetv_record_duplicate_existing",
                        fallback: "Already on Dispatcharr: %1$s, %2$s – %3$s",
                        title.isEmpty ? channelName : title,
                        LiveTVGlassDvr.formatTime(epochMs: existing.startEpochMs, nowEpochMs: now),
                        LiveTVGlassDvr.formatTime(epochMs: existing.endEpochMs, nowEpochMs: now)
                    )
                )
            } else if let checkError = prompt.checkError {
                Text(LiveTVGlassRefreshFormat.failurePrefix + checkError.message)
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: onCancel) {
                LiveTVGlassMenuRowLabel(text: L10n.string("action_cancel", fallback: "Cancel"), color: nil, trailing: nil)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($cancelFocused)
            if let onExtend, prompt.canExtend {
                Button(action: onExtend) {
                    LiveTVGlassMenuRowLabel(
                        text: L10n.string("livetv_record_duplicate_extend", fallback: "Add 1 hour to that recording"),
                        color: nil,
                        trailing: nil
                    )
                }
                .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            }
            Button(action: onRecordAnyway) {
                LiveTVGlassMenuRowLabel(text: L10n.string("livetv_record_duplicate_anyway", fallback: "Record anyway"), color: nil, trailing: nil)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        }
        .onAppear { DispatchQueue.main.async { cancelFocused = true } }
        .onExitCommand { onCancel() }
    }
}

// MARK: - Programme dialog rows (Android `:607-632`)

/// The programme dialog's record rows for T9's slot (`LiveTVGlassReminders.swift`, "Record rows"): "Record this
/// program", "This program + 1 h", "Record series", then "Scheduling on Dispatcharr…" and the result line. Nothing on
/// a channel that can't be recorded. The first row takes focus on appear.
struct LiveTVGlassProgrammeRecordRows: View {
    @ObservedObject var centre: LiveTVGlassRecordingCenter = .shared

    @FocusState private var firstRowFocused: Bool

    var body: some View {
        if let state = centre.programme, state.canRecord {
            Button {
                centre.recordProgramme(plusOneHour: false)
            } label: {
                LiveTVGlassMenuRowLabel(text: L10n.string("livetv_record_programme_action", fallback: "Record this program"), color: nil, trailing: nil)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($firstRowFocused)
            .onAppear { DispatchQueue.main.async { firstRowFocused = true } }
            Button {
                centre.recordProgramme(plusOneHour: true)
            } label: {
                LiveTVGlassMenuRowLabel(text: L10n.string("livetv_record_this_program_plus_1h", fallback: "This program + 1 h"), color: nil, trailing: nil)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            Button {
                centre.recordSeries()
            } label: {
                LiveTVGlassMenuRowLabel(text: L10n.string("livetv_record_series", fallback: "Record series"), color: nil, trailing: nil)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            if state.submitting {
                LiveTVGlassRecordingInfoLine(text: L10n.string("livetv_record_scheduling", fallback: "Scheduling on Dispatcharr…"))
            }
            LiveTVGlassDvrMessageLine(message: state.message)
        }
    }
}

// MARK: - Shared pieces

/// Android `LiveTvDvrMessageLine` (`:430-450`): the ✓/✕ result line; nothing for nil.
struct LiveTVGlassDvrMessageLine: View {
    let message: LiveTVGlassRecordingCenter.Message?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        if let message {
            let line = Self.line(message, nowEpochMs: LiveTVGlassRecordingCenter.nowEpochMs())
            Text((line.failed ? LiveTVGlassRefreshFormat.failurePrefix : LiveTVGlassRefreshFormat.successPrefix) + line.text)
                .font(T.bodySmall)
                .foregroundColor(line.failed ? T.error : T.success)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func line(_ message: LiveTVGlassRecordingCenter.Message, nowEpochMs: Int64) -> (text: String, failed: Bool) {
        switch message {
        case .scheduled(let start, let end):
            return (L10n.format(
                "livetv_record_scheduled",
                fallback: "Scheduled on Dispatcharr: %1$s – %2$s",
                LiveTVGlassDvr.formatTime(epochMs: start, nowEpochMs: nowEpochMs),
                LiveTVGlassDvr.formatTime(epochMs: end, nowEpochMs: nowEpochMs)
            ), false)
        case .failed(let error):
            return (error.message, true)
        case .seriesSaved(let count):
            return (L10n.format(
                "livetv_record_series_saved",
                fallback: "Series rule saved on Dispatcharr: %1$d recordings scheduled from the guide so far",
                count
            ), false)
        case .extended(let end):
            return (L10n.format(
                "livetv_record_extended",
                fallback: "Recording now ends at %1$s",
                LiveTVGlassDvr.formatTime(epochMs: end, nowEpochMs: nowEpochMs)
            ), false)
        }
    }
}

/// Android `LiveTvMenuStyle.infoLineStyle` / `infoLineColor`.
private struct LiveTVGlassRecordingInfoLine: View {
    let text: String

    private typealias T = LiveTVGlassTokens

    var body: some View {
        Text(text)
            .font(T.bodySmall)
            .foregroundColor(T.mutedContent)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// `LiveTVGlassReminderDialogShell` (`LiveTVGlassReminders.swift:581-605`) with an optional subtitle: the record menu
/// has a title only.
private struct LiveTVGlassRecordingDialogShell<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    private typealias T = LiveTVGlassTokens

    init(title: String, subtitle: String?, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            Text(title)
                .font(T.titleSmall)
                .foregroundColor(T.content)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(T.bodySmall)
                    .foregroundColor(T.mutedContent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
    }
}
