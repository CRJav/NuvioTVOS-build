import BackgroundTasks
import Foundation
import SwiftUI

/// Glass Live TV's background refresh (2.2.1 T9; Android LiveTvRefreshScheduler.kt): one BGProcessingTask that
/// reloads the active profile's stale providers while the app is closed. It stands in for Android's two periodic
/// jobs (channels every 6 h, guide every 12 h): each run picks a provider's mode from its stored refresh times
/// (`LiveTVGlassRefreshStore`). When it runs is the system's choice (tvOS limit L1); `earliestBeginDate` only says
/// when the next provider falls due. With the "Nuvio Home Live TV" switch off, nothing is ever submitted and a
/// launched run completes at once without touching any store.
enum LiveTVGlassBackgroundRefresh {
    /// Listed under BGTaskSchedulerPermittedIdentifiers in Info.plist (`processing` in UIBackgroundModes).
    static let taskIdentifier = "com.nuvio.tv.livetv.refresh"

    private static var isRegistered = false

    /// Called once from the app's init, whatever the switch. Apple: registration must finish before the end of
    /// applicationDidFinishLaunching; `register` returns false when the identifier is missing from Info.plist.
    /// Never submits: `sync` does, from the root driver, only with the switch on.
    static func register() {
        guard !isRegistered else { return }
        isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            handle(task)
        }
    }

    // MARK: - Scheduling

    /// Brings the pending request in line with the switch. An active profile: switch on submits (a new request
    /// replaces the pending one), switch off cancels. No active profile (the profile picker): cancels only when no
    /// profile has the switch on, else leaves the pending request as it is.
    static func sync(activeProfileID: String?, profileIDs: [String]) {
        guard let profileID = activeProfileID, !profileID.isEmpty else {
            if !profileIDs.contains(where: { LiveTVGlassSwitch.isOn(profileID: $0) }) {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            }
            return
        }
        guard LiveTVGlassSwitch.isOn(profileID: profileID) else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let times = LiveTVGlassRefreshStore(profileID: profileID)?.load() ?? [:]
        let providerTimes = enabledSources(profileID: profileID).map { source in
            (playlistMs: times[source.id.uuidString]?.playlistMs, guideMs: times[source.id.uuidString]?.guideMs)
        }
        let now = Date()
        let dueMs = nextDueMs(times: providerTimes, nowMs: LiveTVGlassStores.epochMs(now))
        let request = BGProcessingTaskRequest(identifier: taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        request.earliestBeginDate = LiveTVGlassStores.date(epochMs: dueMs)
        var status = loadStatus()
        status.submittedAt = now
        guard isRegistered else {
            status.submitError = "not registered"
            saveStatus(status)
            return
        }
        do {
            // `submit(_:)` stays: the target is tvOS 18; it is deprecated only in the 27 SDK.
            try BGTaskScheduler.shared.submit(request)
            status.submitError = nil
        } catch {
            status.submitError = describe(error)
        }
        saveStatus(status)
    }

    /// Drops the pending request (the root driver, before syncing a changed profile).
    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    /// The enabled sources of a profile; none when the store can't be read.
    private static func enabledSources(profileID: String) -> [IPTVSource] {
        do {
            return try IPTVSourceStore().load(profileID: profileID).filter(\.isEnabled)
        } catch {
            return []
        }
    }

    private static func describe(_ error: Error) -> String {
        if let schedulerError = error as? BGTaskScheduler.Error {
            switch schedulerError.code {
            case .notPermitted: return "notPermitted"
            case .tooManyPendingTaskRequests: return "tooManyPendingTaskRequests"
            case .unavailable: return "unavailable"
            default: return "code \(schedulerError.code.rawValue)"
            }
        }
        return String(describing: error)
    }

    // MARK: - Run

    private static func handle(_ task: BGTask) {
        let work = Task { @MainActor in await run(task) }
        task.expirationHandler = { work.cancel() }
    }

    /// Calls `setTaskCompleted` exactly once on every path.
    @MainActor
    private static func run(_ task: BGTask) async {
        // Launched in the background, nothing has loaded the profile yet: the last active one, as the app's
        // own launch picks it (as TopShelfBackgroundRefresh does).
        if ProfileSettings.activeProfileID == nil {
            _ = ProfileViewModel()
        }
        guard let profileID = ProfileSettings.activeProfileID, !profileID.isEmpty,
              LiveTVGlassSwitch.isOn(profileID: profileID) else {
            task.setTaskCompleted(success: true)
            return
        }
        let times = LiveTVGlassRefreshStore(profileID: profileID)?.load() ?? [:]
        let nowMs = LiveTVGlassStores.epochMs(Date())
        var stale: [(source: IPTVSource, mode: LiveTVGlassReloader.Mode)] = []
        for source in enabledSources(profileID: profileID) {
            let time = times[source.id.uuidString]
            if let reloadMode = mode(playlistMs: time?.playlistMs, guideMs: time?.guideMs, nowMs: nowMs) {
                stale.append((source: source, mode: reloadMode))
            }
        }
        var reloaded = 0
        var failures = 0
        for entry in stale {
            if Task.isCancelled { break }
            let outcome = await LiveTVGlassReloader.shared.run(profileID: profileID, source: entry.source, mode: entry.mode)
            if let outcome {
                if outcome.failed { failures += 1 } else { reloaded += 1 }
            }
        }
        // 2.5 T6: the film lists that are due, after the channels.
        failures += await LiveTVGlassFilmRefresher.shared.runDueJobs(profileID: profileID).failed
        let expired = Task.isCancelled
        var status = loadStatus()
        status.lastRunAt = Date()
        if expired {
            status.lastResult = "expired"
        } else if stale.isEmpty {
            status.lastResult = "nothing stale"
        } else {
            status.lastResult = "reloaded \(reloaded) of \(stale.count) stale"
        }
        saveStatus(status)
        sync(activeProfileID: profileID, profileIDs: [profileID])
        task.setTaskCompleted(success: !expired && failures == 0)
    }

    // MARK: - Ages (plain Int64 ms, no Foundation types)

    /// Android LiveTvRefreshScheduler.kt:34 (channels every 6 h) and :39 (guide every 12 h).
    static let channelsMaxAgeMs: Int64 = 6 * 60 * 60 * 1000
    static let guideMaxAgeMs: Int64 = 12 * 60 * 60 * 1000
    /// The soonest a next run is asked for.
    static let minDelayMs: Int64 = 15 * 60 * 1000

    /// A provider's reload: channels and guide when the playlist was never loaded or is 6 h old; the guide only
    /// when the guide (or, never loaded, the playlist) is 12 h old; nil when fresh.
    static func mode(playlistMs: Int64?, guideMs: Int64?, nowMs: Int64) -> LiveTVGlassReloader.Mode? {
        guard let playlistMs, nowMs - playlistMs < channelsMaxAgeMs else { return .channelsAndGuide }
        if nowMs - (guideMs ?? playlistMs) >= guideMaxAgeMs { return .guideOnly }
        return nil
    }

    /// When the next provider falls due: the earliest of each provider's playlist + 6 h and (guide ?? playlist)
    /// + 12 h (a never-loaded playlist is due now, as `mode` calls it stale), clamped to [now + 15 min, now + 6 h]; now + 6 h with none.
    static func nextDueMs(times: [(playlistMs: Int64?, guideMs: Int64?)], nowMs: Int64) -> Int64 {
        let earliest = nowMs + minDelayMs
        let latest = nowMs + channelsMaxAgeMs
        var due = latest
        for time in times {
            let playlistMs = time.playlistMs ?? (nowMs - channelsMaxAgeMs)
            due = min(due, playlistMs + channelsMaxAgeMs, (time.guideMs ?? playlistMs) + guideMaxAgeMs)
        }
        return max(earliest, min(due, latest))
    }

    // MARK: - Status

    /// The last run and the last submit. Written only with the switch on; its Settings readout (2.2.1) was removed in
    /// 2.3 T2 after item 20 passed on build 97.
    struct Status: Codable, Equatable {
        var lastRunAt: Date?
        var lastResult: String?
        var submittedAt: Date?
        var submitError: String?
    }

    private static let statusKey = "nuvio.tv.livetv.glass.backgroundRefresh.v1"

    static func loadStatus() -> Status {
        guard let data = UserDefaults.standard.data(forKey: statusKey),
              let status = try? JSONDecoder().decode(Status.self, from: data) else { return Status() }
        return status
    }

    private static func saveStatus(_ status: Status) {
        guard let data = try? JSONEncoder().encode(status) else { return }
        UserDefaults.standard.set(data, forKey: statusKey)
    }
}

/// The root's child (ContentView's ZStack): keeps the pending request in line with the active profile, its switch
/// and the profile list. Draws nothing; with the switch off it only cancels (a no-op when nothing is pending).
struct LiveTVGlassBackgroundRefreshDriver: View {
    let profileID: String?
    let profileIDs: [String]

    @AppStorage(LiveTVGlassSwitch.storageKey) private var on = LiveTVGlassSwitch.defaultValue
    // 2.5 T6: a return to the foreground looks for film lists that are due.
    @Environment(\.scenePhase) private var scenePhase
    @State private var wasInBackground = false

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { sync() }
            .onChange(of: profileID) { _, _ in
                LiveTVGlassBackgroundRefresh.cancel()
                sync()
            }
            .onChange(of: on) { _, _ in sync() }
            .onChange(of: profileIDs) { _, _ in sync() }
            .onChange(of: scenePhase) { _, phase in // 2.5 T6
                if phase == .background {
                    wasInBackground = true
                } else if phase == .active, wasInBackground {
                    wasInBackground = false
                    checkFilms()
                }
            }
    }

    private func sync() {
        LiveTVGlassBackgroundRefresh.sync(activeProfileID: profileID, profileIDs: profileIDs)
        checkFilms()
    }

    /// 2.5 T6: does nothing with the switch off.
    private func checkFilms() {
        guard let profileID else { return }
        LiveTVGlassFilmRefresher.shared.checkAtStart(profileID: profileID)
    }
}
