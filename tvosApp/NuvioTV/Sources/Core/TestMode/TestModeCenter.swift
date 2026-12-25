import Combine
import SwiftUI
import UIKit

/// Settings > Advanced > Diagnostics > Test Mode. One value for the whole Apple TV in the standard defaults: not in
/// `SettingsKey.all`, so it is never copied into a profile, synced or cleared by Reset Settings.
/// Off by itself 12 hours after it was turned on (review 17, 4).
enum TestModeSwitch {
    static let key = "nuvio.tv.testMode"
    /// When it was turned on (`timeIntervalSince1970`).
    static let sinceKey = "nuvio.tv.testModeSince"
    static let lifetime: TimeInterval = 12 * 3600

    /// Off when nothing is stored. Safe on any thread.
    static var isOn: Bool { isOn(in: .standard, now: Date()) }

    static func isOn(in defaults: UserDefaults, now: Date) -> Bool {
        timeLeft(in: defaults, now: now) != nil
    }

    /// nil when off: also without a stored time, or with a clock before it. With the mode off this is one read.
    static func timeLeft(in defaults: UserDefaults, now: Date) -> TimeInterval? {
        guard defaults.bool(forKey: key), let since = defaults.object(forKey: sinceKey) as? Double else { return nil }
        let age = now.timeIntervalSince1970 - since
        guard age >= 0, age < lifetime else { return nil }
        return lifetime - age
    }
}

/// The engine's last `avioFetchedMB`, noted on engine threads by `LiveTVGlassLiveTrace`.
enum TestModeAvio {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastMB: Int?

    /// The kept `key=value` tokens of one memprobe line; nothing with the mode off.
    static func note(_ tokens: [Substring]) {
        guard TestModeSwitch.isOn else { return }
        let key = "avioFetchedMB="
        guard let token = tokens.first(where: { $0.hasPrefix(key) }),
              let value = Double(token.dropFirst(key.count)), value.isFinite, abs(value) < 1_000_000_000 else { return }
        lock.lock()
        lastMB = Int(value)
        lock.unlock()
    }

    static var last: Int? {
        lock.lock()
        defer { lock.unlock() }
        return lastMB
    }

    static func clear() {
        lock.lock()
        lastMB = nil
        lock.unlock()
    }
}

/// The player as the state line shows it; never its error text or title.
@MainActor
protocol TestModePlayer: AnyObject {
    var testModeStatus: TestModeState.Player { get }
    var testModePosition: Double? { get }
    var testModeLength: Double? { get }
}

/// The TV check's test mode (docs/reviews/test-mode-plan.md): the switch, the link in progress, the names the screens
/// report and the state server. With the mode off nothing here runs or records.
@MainActor
final class TestModeCenter: ObservableObject {
    static let shared = TestModeCenter()

    /// 47811 and 47812 are `AniListLoginServer`'s and `SubtitleFontUploadServer`'s.
    nonisolated static let port: UInt16 = 47813
    nonisolated static let path = "/state"

    struct Request: Equatable, Sendable {
        let id: UUID
        let link: TestModeLink
        /// The active profile when the link came; a screen of another one never takes it.
        let profileID: String
    }

    /// Starts a state server and returns its stop.
    typealias ServerStart = @MainActor (
        _ changed: @escaping @Sendable (PlaybackDiagnosticExportServer.State) -> Void
    ) -> (@MainActor () -> Void)

    @Published private(set) var isOn: Bool
    /// 2.4 T110: "Catch up after tune-in" takes every track for Dolby, so its jump runs on an AAC channel. Never stored:
    /// off at every switch-on, at every start of the app and with the mode.
    @Published private var asDolby = false
    /// The request a screen may take now (`handOver`).
    @Published private(set) var pending: Request?

    // Not published: focus and results must not redraw anything.
    private(set) var seq = 0
    private(set) var link: TestModeState.Link?
    private(set) var focus: TestModeFocus?
    private(set) var screen: TestModeState.Screen = .other
    /// Closes the two covers a link may close (Diagnostic History, Live TV's settings); each listener only clears its own flag.
    let closeCovers = PassthroughSubject<Void, Never>()

    /// The request in progress, until `finish`.
    private var current: Request?
    private var watchdog: Task<Void, Never>?
    /// Stops what the taken request started, when it ends other than `ok`.
    private var abandon: (@MainActor () -> Void)?
    private var focusOwner: UUID?
    private var blocks: Set<UUID> = []
    private weak var player: (any TestModePlayer)?

    private let defaults: UserDefaults
    private let linkTimeout: TimeInterval
    private let serverRetryDelay: TimeInterval
    private let now: () -> Date
    private let checkInterval: TimeInterval
    private let startServer: ServerStart?
    private var stopServer: (@MainActor () -> Void)?
    /// New at every open and close: an older server's word or an older pause does nothing, so there is one listener
    /// and one chain of tries.
    private var serverToken = UUID()
    private var inBackground = false
    /// Turns the mode off at its time while the app is in front.
    private var expiryWatch: Task<Void, Never>?

    init(
        defaults: UserDefaults = .standard,
        linkTimeout: TimeInterval = 20,
        serverRetryDelay: TimeInterval = 2, // was 1, three times
        now: @escaping () -> Date = Date.init,
        checkInterval: TimeInterval = 60,
        startServer: ServerStart? = nil
    ) {
        self.defaults = defaults
        self.linkTimeout = linkTimeout
        self.serverRetryDelay = serverRetryDelay
        self.now = now
        self.checkInterval = checkInterval
        self.startServer = startServer
        let live = TestModeSwitch.isOn(in: defaults, now: now())
        isOn = live
        // Over: stored as off, so a later clock change cannot bring it back.
        if !live, defaults.bool(forKey: TestModeSwitch.key) { defaults.set(false, forKey: TestModeSwitch.key) }
    }

    // MARK: - Switch

    /// `isOn` and its 12 hours are not over: what every guard asks, as `isOn` itself changes only when someone looks.
    private var isLive: Bool { isOn && TestModeSwitch.isOn(in: defaults, now: now()) }

    /// Only this stores the time: no link, relaunch or return makes the 12 hours longer.
    func setOn(_ on: Bool) {
        expireIfDue()
        guard on != isOn else { return }
        guard on else {
            turnOff()
            return
        }
        defaults.set(now().timeIntervalSince1970, forKey: TestModeSwitch.sinceKey)
        defaults.set(true, forKey: TestModeSwitch.key)
        asDolby = false
        isOn = true
        openServer()
        startExpiryWatch()
    }

    /// The override as it counts now; read by the catch-up decision only, which never changes the sound.
    var catchUpAsDolby: Bool { asDolby && isLive }

    func setCatchUpAsDolby(_ on: Bool) {
        asDolby = on && isLive
    }

    /// Turns the mode off when its 12 hours are over or the clock was set back before its start.
    func expireIfDue() {
        guard isOn, !TestModeSwitch.isOn(in: defaults, now: now()) else { return }
        turnOff()
    }

    private func turnOff() {
        defaults.set(false, forKey: TestModeSwitch.key)
        defaults.removeObject(forKey: TestModeSwitch.sinceKey)
        if let current { end(current, .failed) }
        asDolby = false
        isOn = false
        stopExpiryWatch()
        closeServer()
        inBackground = false
        link = nil
        focus = nil
        focusOwner = nil
        screen = .other
        player = nil
        blocks = []
        TestModeAvio.clear()
    }

    func appBecameActive() {
        expireIfDue()
        guard isOn else { return }
        inBackground = false
        openServer()
        startExpiryWatch()
    }

    /// A running link ends here: on return the screens come before the root's profile chooser (review 17, 1).
    func appEnteredBackground() {
        guard isOn else { return }
        inBackground = true
        if let current { end(current, .gate) }
        stopExpiryWatch()
        closeServer()
    }

    /// One watch at a time. It looks at least every `checkInterval`, as a clock change moves the end.
    private func startExpiryWatch() {
        guard isOn, !inBackground, expiryWatch == nil else { return }
        expiryWatch = Task { [weak self] in
            while let wait = self?.expiryWait() {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.expireIfDue()
            }
        }
    }

    /// nil when the mode is off; never 0, so the watch cannot spin.
    private func expiryWait() -> TimeInterval? {
        guard isOn else { return nil }
        let left = TestModeSwitch.timeLeft(in: defaults, now: now()) ?? 0
        return max(0.05, min(left, checkInterval))
    }

    private func stopExpiryWatch() {
        expiryWatch?.cancel()
        expiryWatch = nil
    }

    // MARK: - Links

    /// A link refused before it began; it still replaces one in progress.
    func refuse(_ kind: TestModeLink.Kind?, _ result: TestModeResult) {
        guard isLive else { return }
        if let current { end(current, .replaced) }
        record(kind, result)
    }

    /// The link is accepted: `pending` until a `finish` or the time limit, after which nothing of it may act.
    @discardableResult
    func begin(_ link: TestModeLink, profileID: String) -> Request? {
        guard isLive else { return nil }
        if let current { end(current, .replaced) }
        let request = Request(id: UUID(), link: link, profileID: profileID)
        current = request
        record(link.kind, .pending)
        let nanoseconds = UInt64(linkTimeout * 1_000_000_000)
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.finish(request.id, .timeout)
        }
        return request
    }

    func isCurrent(_ id: UUID) -> Bool {
        isLive && current?.id == id
    }

    /// Asked right before something opens. All of it is read here and now: the caller may be a captured copy of a
    /// screen that is gone, whose own values are old.
    func mayOpen(_ id: UUID, on screen: TestModeState.Screen, profileID: String?) -> Bool {
        isCurrent(id) && !inBackground && !linksBlocked && self.screen == screen
            && current?.profileID == profileID ?? ""
    }

    /// Ends the running request, also one handed over or taken; nothing when there is none.
    func endCurrent(_ result: TestModeResult) {
        guard isLive, let current else { return }
        end(current, result)
    }

    /// The root is done: the screen the link is for may take it.
    func handOver(_ id: UUID) {
        guard isLive, let current, current.id == id else { return }
        pending = current
    }

    /// The handed-over request, when it is for this profile and one of `kinds`.
    func waiting(for profileID: String?, _ kinds: Set<TestModeLink.Kind>) -> Request? {
        guard isLive, let pending, pending.id == current?.id, pending.profileID == profileID ?? "",
              kinds.contains(pending.link.kind) else { return nil }
        return pending
    }

    /// `waiting`, taken: no one gets it a second time. The taker reports with `finish`.
    func take(for profileID: String?, _ kinds: Set<TestModeLink.Kind>) -> Request? {
        guard let request = waiting(for: profileID, kinds) else { return nil }
        pending = nil
        return request
    }

    /// What to stop when the request ends other than `ok` (time limit, another link, the mode turned off).
    func onAbandon(_ id: UUID, _ action: @escaping @MainActor () -> Void) {
        guard isCurrent(id) else { return }
        abandon = action
    }

    /// Ignores a request that is no longer the current one.
    func finish(_ id: UUID, _ result: TestModeResult) {
        guard isLive, let current, current.id == id else { return }
        end(current, result)
    }

    private func end(_ request: Request, _ result: TestModeResult) {
        watchdog?.cancel()
        watchdog = nil
        current = nil
        if pending != nil { pending = nil }
        let abandon = self.abandon
        self.abandon = nil
        if result != .ok { abandon?() }
        record(request.link.kind, result)
    }

    private func record(_ kind: TestModeLink.Kind?, _ result: TestModeResult) {
        link = TestModeState.Link(kind: kind, result: result)
        seq += 1
    }

    // MARK: - Blocks (a PIN or sign-in dialog is up)

    var linksBlocked: Bool { !blocks.isEmpty }

    func block(_ token: UUID) {
        guard isLive else { return }
        blocks.insert(token)
    }

    func unblock(_ token: UUID) {
        blocks.remove(token)
    }

    // MARK: - What the screens report

    /// A name makes `owner` the reporter; nil clears it only from the current reporter, whatever order two views report in.
    func report(_ focus: TestModeFocus?, owner: UUID) {
        guard isLive else { return }
        if let focus {
            focusOwner = owner
            self.focus = focus
        } else if focusOwner == owner {
            focusOwner = nil
            self.focus = nil
        }
    }

    func report(_ screen: TestModeState.Screen) {
        guard isLive else { return }
        self.screen = screen
    }

    func attach(_ player: any TestModePlayer) {
        guard isLive else { return }
        self.player = player
    }

    // MARK: - State line

    func state() -> TestModeState {
        let memory = PlaybackSystemMonitor.memoryUsage()
        return TestModeState(
            seq: seq,
            screen: screen,
            focus: focus,
            player: player?.testModeStatus ?? .none,
            position: player?.testModePosition,
            length: player?.testModeLength,
            tiles: LiveTVGlassMultiviewController.current?.tiles.count ?? 0,
            memoryMB: memory.virtualMB,
            availableMB: memory.availableMB,
            avioMB: TestModeAvio.last,
            asDolby: catchUpAsDolby,
            link: link,
            probe: Self.focusProbe()
        )
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    /// Yes or no for the label and identifier: a Settings row's label can hold a login, so the text goes nowhere.
    private static func focusProbe() -> TestModeState.Probe? {
        guard let window = keyWindow(), let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return nil }
        let label = (item as? NSObject)?.accessibilityLabel
        let identifier = (item as? UIAccessibilityIdentification)?.accessibilityIdentifier
        return TestModeState.Probe(
            className: String(describing: type(of: item)),
            hasLabel: label?.isEmpty == false,
            hasID: identifier?.isEmpty == false
        )
    }

    /// How many controllers are presented over the key window's root, one on another (covers, sheets, alerts).
    static func presentedControllers() -> Int {
        var count = 0
        var controller = keyWindow()?.rootViewController?.presentedViewController
        while let shown = controller {
            count += 1
            controller = shown.presentedViewController
        }
        return count
    }

    // MARK: - Server

    private func openServer() {
        guard isOn, !inBackground, stopServer == nil else { return }
        let token = UUID()
        serverToken = token
        let changed: @Sendable (PlaybackDiagnosticExportServer.State) -> Void = { [weak self] state in
            Task { @MainActor [weak self] in self?.serverChanged(state, token: token) }
        }
        if let startServer {
            stopServer = startServer(changed)
        } else {
            stopServer = startStateServer(changed)
        }
    }

    private func closeServer() {
        serverToken = UUID()
        stopServer?()
        stopServer = nil
    }

    private func serverChanged(_ state: PlaybackDiagnosticExportServer.State, token: UUID) {
        guard token == serverToken else { return }
        switch state {
        case .failed:
            // Again after a pause, without end: the network may come later (review 17, 3).
            closeServer()
            let retryToken = serverToken
            let nanoseconds = UInt64(serverRetryDelay * 1_000_000_000)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: nanoseconds)
                guard let self, self.serverToken == retryToken else { return }
                self.expireIfDue()
                self.openServer()
            }
        case .starting, .ready, .stopped:
            break
        }
    }

    /// nil once the 12 hours are over.
    private func stateLine() -> String? {
        guard isLive else {
            expireIfDue()
            return nil
        }
        return state().line
    }

    private func startStateServer(
        _ changed: @escaping @Sendable (PlaybackDiagnosticExportServer.State) -> Void
    ) -> (@MainActor () -> Void) {
        let server = PlaybackDiagnosticExportServer()
        server.start(port: Self.port, path: Self.path, text: { [weak self] reply in
            Task { @MainActor [weak self] in
                reply(Data(((self?.stateLine() ?? "") + "\n").utf8))
            }
        }, changed: changed)
        return { server.stop() }
    }
}

// MARK: - Views

extension View {
    /// Reports this view's focused control while the mode is on; off, `focus` is not even computed.
    func testModeFocus(_ focus: @autoclosure () -> TestModeFocus?) -> some View {
        modifier(TestModeFocusReporter(focus: TestModeSwitch.isOn ? focus() : nil))
    }

    /// Every test link is refused while this PIN or sign-in dialog is up.
    func testModeBlocksLinks() -> some View {
        modifier(TestModeLinkBlock())
    }
}

private struct TestModeFocusReporter: ViewModifier {
    let focus: TestModeFocus?
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: focus, initial: true) { _, focus in
                TestModeCenter.shared.report(focus, owner: owner)
            }
            .onDisappear { TestModeCenter.shared.report(nil, owner: owner) }
    }
}

private struct TestModeLinkBlock: ViewModifier {
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { TestModeCenter.shared.block(token) }
            .onDisappear { TestModeCenter.shared.unblock(token) }
    }
}

/// The root's child: the screen's fixed word, reported again when the mode is turned on, and the server's start after a
/// launch whose "became active" came before the root was there.
struct TestModeScreenReporter: View {
    let screen: TestModeState.Screen
    @ObservedObject private var center = TestModeCenter.shared

    private struct Key: Equatable {
        let isOn: Bool
        let screen: TestModeState.Screen
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: Key(isOn: center.isOn, screen: screen), initial: true) { _, key in
                center.report(key.screen)
            }
            .onAppear {
                if UIApplication.shared.applicationState == .active { center.appBecameActive() }
            }
    }
}

/// A screen's link consumer: calls `consume` when a handed-over request meets `ready`, in either order.
/// `consume` takes the request itself (`TestModeCenter.take`).
struct TestModeLinkDriver: View {
    var ready = true
    /// Clears the flag of this screen's own cover (`TestModeCenter.closeCovers`).
    var closeCover: () -> Void = {}
    let consume: () -> Void
    @ObservedObject private var center = TestModeCenter.shared

    private struct Key: Equatable {
        let request: UUID?
        let ready: Bool
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: Key(request: center.pending?.id, ready: ready), initial: true) { _, key in
                guard key.ready, key.request != nil else { return }
                consume()
            }
            .onReceive(center.closeCovers) { _ in closeCover() }
    }
}
