import SwiftUI
import Combine
import UIKit

/// Programme reminders of the glass Live TV screen (phase 2.2 T8): the programme dialog with "Remind me"
/// (Android LiveTvRecording.kt:590-632) and the app-wide "Starting soon" pop-up (Android LiveTvReminderHost.kt).
/// Everything here runs only with `LiveTVGlassSwitch` on: the dialog lives in `LiveTVGlassScreen`, the pop-up
/// behind `LiveTVGlassReminderGate`, which draws nothing (no timer, no store read, no observer) when off.
/// Android's "Reminders change the channel" (2.2.1 T7, off by default): the centre's loop asks
/// `LiveTVGlassReminderAction.reminderActionFor` per candidate; off, every candidate shows the dialog (the 2.2 pop-up).
/// Nothing runs in the background (no `UNUserNotificationCenter`).

// MARK: - Prompt up (2.2.1 T11)

/// True while the "Starting soon" prompt is drawn and no controller is presented over the root; the private
/// prompt is the only emitter. The root disables the screens under it and the player's remote capture.
struct LiveTVGlassReminderPromptUpPreference: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

private struct LiveTVGlassReminderPromptUpKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The root's copy of `LiveTVGlassReminderPromptUpPreference`, given to the player.
    var liveTVGlassReminderPromptUp: Bool {
        get { self[LiveTVGlassReminderPromptUpKey.self] }
        set { self[LiveTVGlassReminderPromptUpKey.self] = newValue }
    }
}

// MARK: - Time label

/// Android formatDvrTime (LiveTvRecording.kt:419-427): the same local day shows a short time, else a short date and time.
enum LiveTVGlassReminderTime {
    static func label(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = AppLocaleManager.shared.locale
        formatter.timeStyle = .short
        formatter.dateStyle = Calendar.current.isDate(date, inSameDayAs: now) ? .none : .short
        return formatter.string(from: date)
    }

    /// "<start> – <end>" (Android livetv_record_programme_time).
    static func range(start: Date, end: Date, now: Date) -> String {
        L10n.format(
            "livetv_record_programme_time",
            fallback: "%1$s – %2$s",
            label(start, now: now),
            label(end, now: now)
        )
    }
}

// MARK: - Programme dialog

/// Android's programme dialog (LiveTvRecording.kt:594-632) for a future programme: title, "<channel> · <times>",
/// then "Remind me" / "Cancel reminder". Select toggles the reminder and the dialog stays open (Android
/// toggleReminder, :332-340). tvOS `IPTVProgramme` has no description, so none is shown.
struct LiveTVGlassProgrammeDialog: View {
    @ObservedObject var model: LiveTVGlassModel
    let channel: IPTVBaseChannel
    let programme: IPTVProgramme
    let onClose: () -> Void
    /// The record rows' state (2.4 T9, `LiveTVGlassRecording.swift`): opened with the dialog, closed with it.
    @ObservedObject var centre: LiveTVGlassRecordingCenter = .shared

    private typealias T = LiveTVGlassTokens

    @FocusState private var reminderRowFocused: Bool

    /// The dialog stays mounted (its open and close keyed on it) but draws nothing while the programme flow's duplicate
    /// question is up: the screen's `LiveTVGlassRecordingHost` draws that in its place (Android `:582-592`).
    var body: some View {
        ZStack {
            Color.clear.frame(width: 0, height: 0)
            if centre.programme?.duplicate == nil {
                dialog
            }
        }
        .onAppear {
            centre.open(.programme, channel: channel, programme: programme, profileID: model.profileID)
        }
        .onDisappear { centre.closeProgramme() }
    }

    private var dialog: some View {
        let key = model.reminderKey(channel: channel, programme: programme)
        let hasReminder = key.map { key in model.reminders.contains { $0.key == key } } ?? false
        return LiveTVGlassReminderDialogShell(
            title: programme.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? channel.name : programme.title,
            subtitle: channel.name + " · " + LiveTVGlassReminderTime.range(start: programme.start, end: programme.end, now: Date())
        ) {
            // 2.4 T9: Record rows (LiveTvRecording.kt:607-620); they take focus when they show (Android's first row).
            LiveTVGlassProgrammeRecordRows(centre: centre)
            Button {
                if hasReminder, let key {
                    model.removeReminder(key: key)
                } else {
                    model.addReminder(channel: channel, programme: programme)
                }
            } label: {
                LiveTVGlassMenuRowLabel(
                    text: hasReminder
                        ? L10n.string("livetv_remind_cancel", fallback: "Cancel reminder")
                        : L10n.string("livetv_remind_me", fallback: "Remind me"),
                    color: nil,
                    trailing: nil
                )
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .focused($reminderRowFocused)
        }
        .onAppear {
            // "Record this program" keeps focus when the record rows show (they focus it on their own appear).
            DispatchQueue.main.async { if centre.programme?.canRecord != true { reminderRowFocused = true } }
        }
        .onExitCommand { onClose() }
    }
}

// MARK: - Reminder centre (Android LiveTvReminderViewModel)

/// The app-wide reminder state: the due reminder shown by `LiveTVGlassReminderHost`, Watch's progress and the
/// keys answered this session. Runs (timer and store observer) only between the host's `start` and `stop`.
/// 2.2.1 T7 (Android LiveTvReminderViewModel pickDue): candidates are tried in start order; an auto-switch
/// starts Watch at once with no prompt drawn, and a failed one shows the prompt with its failure line.
@MainActor
final class LiveTVGlassReminderCenter: ObservableObject {
    static let shared = LiveTVGlassReminderCenter()

    /// A Watch handed to the root, waiting for the glass screen's outcome.
    struct PendingWatch: Equatable {
        let channelID: String
        let key: String
    }

    /// Android CHECK_INTERVAL_MS.
    private static let checkInterval: TimeInterval = 15
    /// The early wake before a start is never shorter than this.
    private static let minimumWake: TimeInterval = 0.25

    @Published private(set) var due: LiveTVGlassReminder?
    @Published private(set) var starting = false
    /// Android watchFailed: the last Watch could not start the channel.
    @Published private(set) var showsWatchFailure = false
    /// The due reminder is being switched to by itself (Android autoSwitching): the host draws no prompt.
    @Published private(set) var autoSwitching = false
    /// The first check of this profile ran (Start on the last channel waits for it, Android LiveTvStartOnLastChannel).
    @Published private(set) var firstCheckDone = false
    /// Sent after Watch hands a channel to the root: a glass screen already shown consumes the pending auto-tune.
    let watchRequested = PassthroughSubject<Void, Never>()

    private var profileID = ""
    /// Android answeredKeys: shown and answered this session, in case the store write is slow.
    private var answeredKeys = Set<String>()
    private(set) var pendingWatch: PendingWatch?
    private var onWatch: ((String) -> Bool)?
    /// The one-shot wake of the next check (Android's loop delay).
    private var timer: Timer?
    private var storeObserver: NSObjectProtocol?
    /// Between `run` and `pause`.
    private var running = false
    /// A check in progress: an answer's store notice or Watch's root change does not start a second one.
    private var checking = false
    /// Android appOpenedAt: when this process made the centre.
    private let appOpenedAtMs = LiveTVGlassStores.epochMs(Date())
    /// Android triedKeys and switchedStarts: auto-switched at most once per key and per start time.
    private var triedKeys = Set<String>()
    private var switchedStarts = Set<Int64>()
    /// What the root plays (`start`).
    private var playback: LiveTVGlassReminderPlayback = .off
    /// The scene as last reported; nil before the first report.
    private var sceneActive: Bool?
    private var backgroundSinceMs: Int64?
    /// Times the scene was not active this session: a start inside one reads as passed in the background.
    private var backgroundIntervals: [(fromMs: Int64, toMs: Int64)] = []

    private init() {}

    /// From the host on appear and on each input change. A new profile resets the state; `active` (a settled
    /// screen with the scene active) runs the wake timer and the store observer, and checks at once.
    /// `sceneActive` records when the scene left and came back; `playback` is what the root plays.
    func start(
        profileID: String,
        active: Bool,
        sceneActive: Bool,
        playback: LiveTVGlassReminderPlayback,
        onWatch: @escaping (String) -> Bool
    ) {
        self.onWatch = onWatch
        self.playback = playback
        recordScene(active: sceneActive)
        if profileID != self.profileID {
            reset()
            self.profileID = profileID
        }
        if active, !running {
            run()
        } else if !active, running {
            pause()
        }
        if active { check() }
    }

    /// From the host on disappear (switch off, no profile).
    func stop() {
        pause()
        reset()
        profileID = ""
        onWatch = nil
    }

    /// Android dismiss(): answers the due reminder and hides it.
    func dismiss() {
        guard let reminder = due else { return }
        hide()
        answer(reminder)
    }

    /// Android watch(): a second press while starting is ignored; the root leaves any full-screen screen for
    /// Live TV, whose screen reports the outcome (`watchSucceeded` / `watchFailed`).
    func watch() {
        guard let reminder = due, !starting else { return }
        guard let channelID = reminder.channelID, let onWatch else {
            autoSwitching = false
            showsWatchFailure = true
            return
        }
        starting = true
        showsWatchFailure = false
        guard onWatch(channelID) else {
            starting = false
            autoSwitching = false
            showsWatchFailure = true
            return
        }
        pendingWatch = PendingWatch(channelID: channelID, key: reminder.key)
        watchRequested.send()
    }

    /// The glass screen started the pending channel: answer and hide. A reminder shown since (the Watched one
    /// dismissed before the start) is left as it is (2.2.1 T11).
    func watchSucceeded(channelID: String) {
        guard let pending = pendingWatch, pending.channelID == channelID else { return }
        pendingWatch = nil
        guard let reminder = due, reminder.key == pending.key else { return }
        hide()
        answer(reminder)
    }

    /// The glass screen could not start the pending channel (not found, locked out, no stream address).
    func watchFailed(channelID: String) {
        guard let pending = pendingWatch, pending.channelID == channelID else { return }
        pendingWatch = nil
        guard due?.key == pending.key else { return }
        starting = false
        autoSwitching = false
        showsWatchFailure = true
    }

    /// The glass screen's start of the pending channel was cancelled (Live TV left, another channel chosen):
    /// Watch can be pressed again, with no failure line (root's review 1 finding 3).
    func watchCancelled(channelID: String) {
        guard let pending = pendingWatch, pending.channelID == channelID else { return }
        pendingWatch = nil
        guard due?.key == pending.key else { return }
        starting = false
        // An auto-switch cancelled shows the prompt (else the hidden reminder would hold every later check).
        autoSwitching = false
    }

    /// The lineup matched the pending id to another base channel (a backup's id).
    func pendingWatchMoved(from oldID: String, to newID: String) {
        guard let pending = pendingWatch, pending.channelID == oldID, oldID != newID else { return }
        pendingWatch = PendingWatch(channelID: newID, key: pending.key)
    }

    // MARK: Private

    /// Android's loop body: picks only while nothing is shown, then sets the next wake.
    private func check() {
        guard running, !checking else { return }
        checking = true
        defer { checking = false }
        let nowMs = LiveTVGlassStores.epochMs(Date())
        let stored = LiveTVGlassReminderStore(profileID: profileID)?.load() ?? []
        if due == nil { pickDue(stored, nowMs: nowMs) }
        firstCheckDone = true
        scheduleWake(stored, nowMs: nowMs)
    }

    /// Android pickDue: the lead-window candidates not answered, earliest start first (ties by key), each asked
    /// `reminderActionFor`: wait skips, nothing answers and goes on, the dialog or an auto-switch stops. The setting
    /// is read on each check; off, the first candidate shows the dialog (as `LiveTVGlassReminder.due` picked).
    private func pickDue(_ stored: [LiveTVGlassReminder], nowMs: Int64) {
        let changeChannel = LiveTVGlassDisplayOptions(profileID: profileID)?.remindersChangeChannel ?? false
        let candidates = stored
            .filter {
                !answeredKeys.contains($0.key) && nowMs >= $0.startMs - LiveTVGlassReminder.leadMs && nowMs < $0.stopMs
            }
            .sorted { lhs, rhs in
                lhs.startMs == rhs.startMs ? lhs.key < rhs.key : lhs.startMs < rhs.startMs
            }
        for reminder in candidates {
            let action = LiveTVGlassReminderAction.reminderActionFor(
                key: reminder.key,
                startMs: reminder.startMs,
                reminderChannelID: reminder.channelID,
                nowMs: nowMs,
                changeChannel: changeChannel,
                playback: playback,
                foreground: isForeground(atMs: reminder.startMs),
                triedKeys: triedKeys,
                switchedStarts: switchedStarts,
                appOpenedAtMs: appOpenedAtMs
            )
            switch action {
            case .wait:
                continue
            case .nothing:
                answer(reminder)
            case .showDialog:
                show(reminder, autoSwitching: false)
                return
            case .autoSwitch:
                triedKeys.insert(reminder.key)
                switchedStarts.insert(reminder.startMs)
                show(reminder, autoSwitching: true)
                watch()
                return
            }
        }
    }

    private func show(_ reminder: LiveTVGlassReminder, autoSwitching: Bool) {
        starting = false
        showsWatchFailure = false
        self.autoSwitching = autoSwitching
        due = reminder
    }

    /// The scene is active and the start did not pass while it was not (Android's loop would not have run).
    private func isForeground(atMs startMs: Int64) -> Bool {
        guard sceneActive == true else { return false }
        return !backgroundIntervals.contains { $0.fromMs <= startMs && startMs < $0.toMs }
    }

    private func recordScene(active: Bool) {
        guard active != sceneActive else { return }
        let nowMs = LiveTVGlassStores.epochMs(Date())
        if !active {
            backgroundSinceMs = nowMs
        } else if let since = backgroundSinceMs {
            backgroundIntervals.append((fromMs: since, toMs: nowMs))
            backgroundSinceMs = nil
        }
        sceneActive = active
    }

    /// Android's loop delay: 15 s, or sooner at the next unanswered future start (not under 0.25 s).
    private func scheduleWake(_ stored: [LiveTVGlassReminder], nowMs: Int64) {
        timer?.invalidate()
        var interval = Self.checkInterval
        let nextStartMs = stored.filter { !answeredKeys.contains($0.key) && $0.startMs > nowMs }.map(\.startMs).min()
        if let nextStartMs {
            interval = min(interval, TimeInterval(nextStartMs - nowMs) / 1000)
        }
        interval = max(interval, Self.minimumWake)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Android answer(): remembered for the session and removed from the store.
    private func answer(_ reminder: LiveTVGlassReminder) {
        answeredKeys.insert(reminder.key)
        guard let store = LiveTVGlassReminderStore(profileID: profileID) else { return }
        let nowMs = LiveTVGlassStores.epochMs(Date())
        store.save(LiveTVGlassReminder.removing(key: reminder.key, from: store.load(), nowMs: nowMs), nowMs: nowMs)
    }

    private func hide() {
        due = nil
        starting = false
        showsWatchFailure = false
        autoSwitching = false
    }

    private func reset() {
        hide()
        answeredKeys = []
        pendingWatch = nil
        triedKeys = []
        switchedStarts = []
        firstCheckDone = false
    }

    /// The wake timer is set by each check (`scheduleWake`).
    private func run() {
        running = true
        storeObserver = NotificationCenter.default.addObserver(
            forName: LiveTVGlassReminderStore.didChange, object: nil, queue: .main
        ) { [weak self] note in
            let changedID = note.object as? String
            MainActor.assumeIsolated {
                guard let self, changedID == self.profileID else { return }
                self.check()
            }
        }
    }

    private func pause() {
        running = false
        timer?.invalidate()
        timer = nil
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
        storeObserver = nil
    }
}

// MARK: - Gate and host (Android LiveTvReminderHost)

/// The root's child (ContentView's ZStack): the pop-up host only with the glass switch on (read from the
/// profile's suite through the root's `defaultAppStorage`) and a profile; else nothing.
struct LiveTVGlassReminderGate: View {
    let profileID: String
    /// A settled screen: not sign-in or profile selection, the initial screen resolved, no profile being prepared.
    let settled: Bool
    /// What the root plays (2.2.1 T7): a Live TV channel, another player or Multi-View, or nothing.
    let playback: LiveTVGlassReminderPlayback
    /// The root's Watch: leaves any full-screen screen for Live TV with the channel pending; false when Live TV can't open.
    let onWatch: (String) -> Bool

    @AppStorage(LiveTVGlassSwitch.storageKey) private var on = LiveTVGlassSwitch.defaultValue

    var body: some View {
        if on, !profileID.isEmpty {
            LiveTVGlassReminderHost(profileID: profileID, settled: settled, playback: playback, onWatch: onWatch)
        }
    }
}

/// Drawn over every screen, the player included (Android draws it above its nav graph). Checks on appear,
/// every 15 s (sooner before a start) and on each store change, only while the scene is active and the screen
/// settled. No prompt while the centre switches by itself (2.2.1 T7).
struct LiveTVGlassReminderHost: View {
    let profileID: String
    let settled: Bool
    let playback: LiveTVGlassReminderPlayback
    let onWatch: (String) -> Bool

    @ObservedObject private var center = LiveTVGlassReminderCenter.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if settled, let due = center.due, !center.autoSwitching {
                LiveTVGlassReminderPrompt(
                    reminder: due,
                    starting: center.starting,
                    failed: center.showsWatchFailure,
                    onWatch: { center.watch() },
                    onDismiss: { center.dismiss() }
                )
                .id(due.key)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { sync() }
        .onDisappear { center.stop() }
        .onChange(of: profileID) { _, _ in sync() }
        .onChange(of: settled) { _, _ in sync() }
        .onChange(of: scenePhase) { _, _ in sync() }
        .onChange(of: playback) { _, _ in sync() }
    }

    private func sync() {
        center.start(
            profileID: profileID,
            active: settled && scenePhase == .active,
            sceneActive: scenePhase == .active,
            playback: playback,
            onWatch: onWatch
        )
    }
}

/// Android LiveTvReminderHost's dialog (:270-296): "Starting soon: <title>", "<channel> · <times>", Watch
/// ("Starting…" while starting), Dismiss, and the failure line after a failed Watch. Back = Dismiss.
private struct LiveTVGlassReminderPrompt: View {
    let reminder: LiveTVGlassReminder
    let starting: Bool
    let failed: Bool
    let onWatch: () -> Void
    let onDismiss: () -> Void

    private enum Row: Hashable {
        case watch, dismiss
    }

    private typealias T = LiveTVGlassTokens

    @FocusState private var focusedRow: Row?
    /// A controller is presented over the root (a full-screen cover): the prompt is under it (2.2.1 T11).
    /// Starts true (review 1 finding 3): nothing under a cover is disabled before `onAppear` reads the window.
    @State private var modalUp = true // was false
    /// The 1 s re-read of `modalUp` while covered (2.2.1 T26).
    private static let coverTick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        LiveTVGlassReminderDialogShell(
            title: L10n.format("livetv_remind_prompt_title", fallback: "Starting soon: %1$s", reminder.title),
            subtitle: reminder.channelName + " · " + LiveTVGlassReminderTime.range(
                start: Date(timeIntervalSince1970: TimeInterval(reminder.startMs) / 1000),
                end: Date(timeIntervalSince1970: TimeInterval(reminder.stopMs) / 1000),
                now: Date()
            )
        ) {
            row(
                starting
                    ? L10n.string("livetv_remind_starting", fallback: "Starting…")
                    : L10n.string("livetv_remind_watch", fallback: "Watch"),
                id: .watch,
                action: onWatch
            )
            row(L10n.string("livetv_remind_dismiss", fallback: "Dismiss"), id: .dismiss, action: onDismiss)
            if failed {
                Text(LiveTVGlassRefreshFormat.failurePrefix + L10n.string(
                    "livetv_remind_watch_failed",
                    fallback: "This channel could not be started (removed, locked, or no stream address)."
                ))
                .font(T.bodySmall)
                .foregroundColor(T.error)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            DispatchQueue.main.async { focusedRow = .watch }
            refreshModalUp()
        }
        // Root's review 1 finding 1: focus that leaves the two rows comes back to Watch (a modal pop-up).
        .onChange(of: focusedRow) { _, new in
            if new == nil { focusedRow = .watch }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIFocusSystem.didUpdateNotification)) { _ in
            refreshModalUp()
        }
        // While covered, the window is re-read each second too: a cover's close is seen without a focus update
        // (2.2.1 T26).
        .onReceive(Self.coverTick) { _ in
            if modalUp { updateModalUp() }
        }
        // Back = Dismiss only when not covered (2.2.1 T26): under the Settings > Live TV cover, the Menu press that
        // leaves the cover also reached here and answered the unseen reminder (build 97 item 22).
        .onExitCommand(perform: modalUp ? nil : { onDismiss() })
        // The root disables what is under the prompt while it is drawn and not covered (2.2.1 T11).
        .preference(key: LiveTVGlassReminderPromptUpPreference.self, value: !modalUp)
    }

    /// Now and once more 0.5 s later (a cover's dismissal finishes after its last focus update).
    private func refreshModalUp() {
        updateModalUp()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { updateModalUp() }
    }

    private func updateModalUp() {
        let up = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?
            .rootViewController?
            .presentedViewController != nil
        guard up != modalUp else { return }
        modalUp = up
        if !up, focusedRow == nil { focusedRow = .watch }
    }

    private func row(_ text: String, id: Row, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LiveTVGlassMenuRowLabel(text: text, color: nil, trailing: nil)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: id)
    }
}

// MARK: - Shell

/// The glass panel shell (as `LiveTVGlassLocks.swift`'s PIN shell, at the channel menu's width) centred by
/// its parent: title, subtitle, then the rows.
struct LiveTVGlassReminderDialogShell<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    private typealias T = LiveTVGlassTokens

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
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
            Text(subtitle)
                .font(T.bodySmall)
                .foregroundColor(T.mutedContent)
                .fixedSize(horizontal: false, vertical: true)
            content
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
    }
}

// MARK: - Test reminder (2.2.1 T18)

/// Test aid, not on Android, kept until the developer drops it (2.2.1 T18): Settings > Live TV "Test reminder" saves
/// one reminder on the first channel whose lead window opens in 30 s, so the "Starting soon" pop-up can be seen
/// without waiting for a programme. Only with `LiveTVGlassSwitch` on and a profile; else nothing is written.
enum LiveTVGlassTestReminder {
    enum Outcome: Equatable {
        case set(channelName: String, fireAt: Date)
        case noChannel
        case off
    }

    /// The pop-up shows this long after the tap.
    static let delayMs: Int64 = 30_000

    @MainActor static func set(profileID: String) -> Outcome {
        guard !profileID.isEmpty, LiveTVGlassSwitch.isOn(profileID: profileID),
              let store = LiveTVGlassReminderStore(profileID: profileID) else { return .off }
        guard let found = firstChannel(profileID: profileID) else { return .noChannel }
        let (channel, key) = found
        let nowMs = LiveTVGlassStores.epochMs(Date())
        let startMs = nowMs + delayMs + LiveTVGlassReminder.leadMs
        let reminder = LiveTVGlassReminder(
            sourceID: channel.sourceID.uuidString,
            channelKey: key,
            channelName: channel.name,
            title: "Test reminder",
            startMs: startMs,
            stopMs: startMs + 30 * 60_000,
            channelID: channel.id
        )
        store.save(LiveTVGlassReminder.adding(reminder, to: store.load(), nowMs: nowMs), nowMs: nowMs)
        return .set(channelName: channel.name, fireAt: Date(timeIntervalSince1970: TimeInterval(nowMs + delayMs) / 1000))
    }

    /// The live model's first channel of its first enabled source; else the first enabled provider's cached lineup.
    @MainActor private static func firstChannel(profileID: String) -> (IPTVBaseChannel, String)? {
        if let model = LiveTVGlassModel.current, model.profileID == profileID,
           !model.preparedLineup.baseChannels.isEmpty {
            let channels = model.preparedLineup.baseChannels
            let enabledIDs = model.sources.filter(\.isEnabled).map(\.id)
            let channel = enabledIDs.lazy.compactMap { id in channels.first { $0.sourceID == id } }.first
                ?? channels[0]
            if let key = model.favoriteKeys[channel.id] { return (channel, key) }
        }
        guard let source = (try? LiveTVGlassProviders(profileID: profileID)?.providers())?.first(where: \.isEnabled),
              let loaded = IPTVLineupDiskCache.shared.loadLineup(profileID: profileID, source: source) else { return nil }
        let lineup = IPTVPreparedLineup.build(
            channels: loaded.snapshot.channels,
            stalkerChannels: loaded.snapshot.stalkerChannels,
            addonChannels: loaded.snapshot.addonChannels,
            sourceID: source.id,
            liveBadge: L10n.string("iptv_live_badge", fallback: "Live"),
            miscCategory: L10n.string("iptv_category_misc", fallback: "Other")
        )
        guard let channel = lineup.baseChannels.first, let key = lineup.favoriteKeys[channel.id] else { return nil }
        return (channel, key)
    }
}
