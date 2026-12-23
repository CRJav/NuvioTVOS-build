import Combine
import SwiftUI

/// Settings > Live TV "Recording" group (2.4 T7): Android LiveTvRecordingSettingsViewModel + LiveTvRecordingRows
/// (settings/LiveTvRecordingSettings.kt:58-505). The Dispatcharr Admin login row (opens the login form), and with a
/// saved login: Remove login, the recordings folder, Auto-delete (picker, then a confirm naming what it would delete
/// now). Also backs the provider cards' "Refresh from provider" (one press at a time across all cards). The page draws
/// the dialogs in its overlay from this model's state. The password lives only in the open form, is never shown,
/// logged or described, and is cleared on failure and when the form closes.

/// Android `LiveTvRecordingLoginForm` (`:61-67`); the password box always starts empty.
struct LiveTVGlassRecordingLoginForm: Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var serverAddress: String
    var username: String
    var password: String = ""
    var checking = false
    var error: LiveTVGlassDvrError?

    /// Never the password.
    var description: String { "LiveTVGlassRecordingLoginForm(checking=\(checking))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["checking": checking]) }

    /// Android `checkAndSave` guard (`:238`) and the button's `enabled` (`:497`).
    var canCheck: Bool {
        !checking && !Self.isBlank(serverAddress) && !Self.isBlank(username) && !password.isEmpty
    }

    static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Android `LiveTvRecordingSettingsViewModel` (`:103-270`).
@MainActor
final class LiveTVGlassRecordingSettingsModel: ObservableObject {
    /// The group row to focus again after a dialog closed; consumed (set back to nil) by the group.
    enum Row: Hashable {
        case login, removeLogin, folder, autoDelete
    }

    /// A card's last "Refresh from provider" result: Android `LiveTvDvrMessage.RefreshStarted` / `.Failed`.
    struct RefreshLine: Equatable {
        let text: String
        let failed: Bool
    }

    let profileID: String
    private let center: LiveTVGlassDvrLoginCenter
    private var cancellables: Set<AnyCancellable> = []

    @Published var form: LiveTVGlassRecordingLoginForm?
    /// "Login accepted: Admin, N recordings" after the last successful check.
    @Published private(set) var lastCheckRecordingCount: Int?
    @Published private(set) var refreshingProviderID: UUID?
    @Published private(set) var refreshLines: [UUID: RefreshLine] = [:]
    @Published private(set) var folder: String?
    @Published private(set) var folderLoading = false
    @Published private(set) var folderError: LiveTVGlassDvrError?
    @Published private(set) var showsAutoDeletePicker = false
    /// A deleting rule waiting on its confirmation; `pendingPreview` nil = still counting.
    @Published private(set) var pendingRule: LiveTVGlassDvrAutoDeleteRule?
    @Published private(set) var pendingPreview: LiveTVGlassDvrAutoDeletePreview?
    @Published private(set) var applyingRule = false
    @Published private(set) var autoDeletedCount: Int?
    @Published private(set) var autoDeleteError: LiveTVGlassDvrError?
    @Published var focusRequest: Row?

    init(profileID: String) {
        self.profileID = profileID
        self.center = LiveTVGlassDvrLoginCenter.shared
        // The login and rule are read live from the center; its changes redraw the group.
        center.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // Android `:125-135`: the folder is read once a login exists, and again when its server or username changes.
        center.$login
            .map { login in [login?.serverUrl ?? "", login?.username ?? ""] }
            .removeDuplicates()
            .sink { [weak self] key in
                guard let self else { return }
                if key[0].isEmpty {
                    self.folder = nil
                    self.folderLoading = false
                    self.folderError = nil
                } else {
                    // After the published value is stored.
                    DispatchQueue.main.async { self.loadFolder() }
                }
            }
            .store(in: &cancellables)
    }

    var login: LiveTVGlassDvrLogin? { center.login }
    var autoDeleteRule: LiveTVGlassDvrAutoDeleteRule { center.autoDeleteRule }

    private static var nowEpochMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: Folder (`:137-153`)

    private func loadFolder() {
        guard login != nil else { return }
        folderLoading = true
        folderError = nil
        Task {
            let result = await center.recordingFolder(profileID: profileID)
            folderLoading = false
            switch result {
            case .success(let value):
                folder = value
                folderError = nil
            case .failure(let error):
                folder = nil
                folderError = error
            }
        }
    }

    func refreshFolder() {
        if login != nil && !folderLoading { loadFolder() }
    }

    // MARK: Auto-delete (`:155-210`)

    func openAutoDeletePicker() {
        showsAutoDeletePicker = true
        autoDeletedCount = nil
        autoDeleteError = nil
    }

    func dismissAutoDeletePicker() {
        showsAutoDeletePicker = false
        focusRequest = .autoDelete
    }

    /// "Keep forever" saves at once; any other rule first counts what it would delete now, then waits on `confirmRule`.
    func chooseRule(_ rule: LiveTVGlassDvrAutoDeleteRule) {
        showsAutoDeletePicker = false
        if rule == .keepForever {
            center.setAutoDeleteRule(rule, profileID: profileID)
            focusRequest = .autoDelete
            return
        }
        pendingRule = rule
        pendingPreview = nil
        autoDeleteError = nil
        Task {
            let list = await center.listRecordings(profileID: profileID)
            switch list {
            case .success(let recordings):
                let preview = LiveTVGlassDvr.autoDeletePreview(
                    LiveTVGlassDvr.recordingsToAutoDelete(recordings, rule: rule, nowEpochMs: Self.nowEpochMs),
                    max: 5
                )
                if pendingRule == rule { pendingPreview = preview }
            case .failure(let error):
                pendingRule = nil
                autoDeleteError = error
                focusRequest = .autoDelete
            }
        }
    }

    func cancelRule() {
        guard !applyingRule else { return }
        pendingRule = nil
        pendingPreview = nil
        focusRequest = .autoDelete
    }

    /// Applies the pending rule once now; saves it only when that pass succeeded, else the old rule stays.
    func confirmRule() {
        guard let rule = pendingRule, !applyingRule, pendingPreview != nil else { return }
        applyingRule = true
        Task {
            let result = await center.applyAutoDelete(rule: rule, profileID: profileID, nowEpochMs: Self.nowEpochMs)
            if case .success = result { center.setAutoDeleteRule(rule, profileID: profileID) }
            applyingRule = false
            pendingRule = nil
            pendingPreview = nil
            switch result {
            case .success(let count):
                autoDeletedCount = count
                autoDeleteError = nil
            case .failure(let error):
                autoDeletedCount = nil
                autoDeleteError = error
            }
            focusRequest = .autoDelete
            loadFolder()
        }
    }

    // MARK: Login (`:212-254`)

    /// Prefill: the saved server's full origin (`scheme://host:port`), else the suggestion from this profile's
    /// providers; the saved username. 2.4 T14 (R1-9): never `displayHostPort` here, whose missing scheme would
    /// re-check an HTTPS login over HTTP; that form is for display only.
    func openForm(sources: [IPTVSource]) {
        let saved = login
        let serverAddress = saved.map { LiveTVGlassDvr.normalizeServerUrl($0.serverUrl) ?? $0.serverUrl }
            ?? LiveTVGlassDvrLoginCenter.suggestedServerAddress(profileID: profileID, sources: sources)
            ?? ""
        form = LiveTVGlassRecordingLoginForm(serverAddress: serverAddress, username: saved?.username ?? "")
    }

    func dismissForm() {
        guard let form, !form.checking else { return }
        self.form = nil
        focusRequest = .login
    }

    func checkAndSave() {
        guard var current = form, current.canCheck else { return }
        current.checking = true
        current.error = nil
        form = current
        let server = current.serverAddress
        let username = current.username
        let password = current.password
        Task {
            let result = await center.checkAndSave(
                serverAddress: server,
                username: username,
                password: password,
                profileID: profileID,
                nowEpochMs: Self.nowEpochMs
            )
            switch result {
            case .success(let check):
                form = nil
                lastCheckRecordingCount = check.recordingCount
                focusRequest = .login
            case .failure(let error):
                guard var failed = form else { return }
                failed.checking = false
                failed.error = error
                failed.password = ""
                form = failed
            }
        }
    }

    func removeLogin() {
        center.removeLogin(profileID: profileID)
        lastCheckRecordingCount = nil
        refreshLines = [:]
        focusRequest = .login
    }

    // MARK: Refresh from provider (`:256-268`)

    /// Dispatcharr refreshes every provider, so one press at a time across all cards.
    func refreshFromProvider(providerID: UUID) {
        guard refreshingProviderID == nil else { return }
        refreshingProviderID = providerID
        refreshLines[providerID] = nil
        Task {
            let result = await center.refreshFromProvider(profileID: profileID)
            let line: RefreshLine
            switch result {
            case .success:
                line = RefreshLine(
                    text: L10n.string(
                        "livetv_refresh_from_provider_done",
                        fallback: "Dispatcharr is re-downloading every provider's playlist now. Reload the playlist here in a few minutes to see the changes."
                    ),
                    failed: false
                )
            case .failure(let error):
                line = RefreshLine(text: error.message, failed: true)
            }
            refreshingProviderID = nil
            refreshLines[providerID] = line
        }
    }
}

// MARK: - Words

enum LiveTVGlassRecordingText {
    /// Android `autoDeleteRuleText` (`:357-362`).
    static func rule(_ rule: LiveTVGlassDvrAutoDeleteRule) -> String {
        switch rule {
        case .keepForever:
            return L10n.string("livetv_recording_keep_forever", fallback: "Keep forever (nothing is deleted)")
        case .keepDays(let days):
            return L10n.format("livetv_recording_keep_days", fallback: "Keep %1$d days", days)
        case .keepNewestPerShow(let count):
            return L10n.format("livetv_recording_keep_newest", fallback: "Keep newest %1$d per show", count)
        }
    }

    static var loginTitle: String {
        L10n.string("livetv_recording_login_title", fallback: "Dispatcharr Admin login")
    }

    static var autoDeleteTitle: String {
        L10n.string("livetv_recording_auto_delete_title", fallback: "Auto-delete")
    }

    static var cancel: String { L10n.string("action_cancel", fallback: "Cancel") }
}

// MARK: - Group

/// Android `LiveTvRecordingRows` (`:272-355`): the group, the result lines under it and the footer.
struct LiveTVGlassRecordingSettingsGroup: View {
    let accentColor: Color
    @ObservedObject var model: LiveTVGlassRecordingSettingsModel
    /// Opens the login form (the page passes its providers for the address suggestion).
    let onOpenForm: () -> Void

    @FocusState private var focusedRow: LiveTVGlassRecordingSettingsModel.Row?

    private typealias T = LiveTVGlassTokens

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: L10n.string("livetv_recording_heading", fallback: "Recording"), subtitle: "") {
                SettingsActionRow(
                    title: LiveTVGlassRecordingText.loginTitle,
                    subtitle: loginSubtitle,
                    value: "",
                    accentColor: accentColor
                ) {
                    onOpenForm()
                }
                .focused($focusedRow, equals: .login)

                if model.login != nil {
                    SettingsActionRow(
                        title: L10n.string("livetv_recording_remove", fallback: "Remove login"),
                        subtitle: "",
                        value: "",
                        accentColor: accentColor
                    ) {
                        model.removeLogin()
                    }
                    .focused($focusedRow, equals: .removeLogin)

                    SettingsActionRow(
                        title: L10n.string("livetv_recording_folder_title", fallback: "Recordings folder on Dispatcharr"),
                        subtitle: folderSubtitle,
                        value: "",
                        accentColor: accentColor
                    ) {
                        model.refreshFolder()
                    }
                    .focused($focusedRow, equals: .folder)

                    SettingsActionRow(
                        title: LiveTVGlassRecordingText.autoDeleteTitle,
                        subtitle: LiveTVGlassRecordingText.rule(model.autoDeleteRule),
                        value: "",
                        accentColor: accentColor
                    ) {
                        model.openAutoDeletePicker()
                    }
                    .focused($focusedRow, equals: .autoDelete)
                }
            }

            if model.login != nil {
                if let count = model.autoDeletedCount {
                    line(
                        L10n.format("livetv_recording_auto_delete_done", fallback: "Auto-delete on: %1$d recordings deleted.", count),
                        color: T.success
                    )
                }
                if let error = model.autoDeleteError {
                    line(error.message, color: T.error)
                }
                if let count = model.lastCheckRecordingCount {
                    line(
                        L10n.format(
                            "livetv_recording_saved_ok",
                            fallback: "Login accepted: Admin, %1$d recordings on Dispatcharr.",
                            count
                        ),
                        color: T.success
                    )
                }
            }
            line(
                L10n.string(
                    "livetv_recording_subtitle",
                    fallback: "For the operator's own devices only. With a Dispatcharr Admin login saved here, this device can schedule recordings on Dispatcharr, play and delete them under Library → Recordings, and ask Dispatcharr to refresh from the provider. Leave it empty on family devices and none of this is shown."
                ),
                color: .white.opacity(0.56)
            )
        }
        .onChange(of: model.focusRequest) { _, request in
            guard let request else { return }
            model.focusRequest = nil
            let target: LiveTVGlassRecordingSettingsModel.Row = model.login == nil ? .login : request
            DispatchQueue.main.async { focusedRow = target }
        }
    }

    private var loginSubtitle: String {
        guard let login = model.login else {
            return L10n.string("livetv_recording_login_none", fallback: "Not set. Recording is off on this device.")
        }
        return L10n.format(
            "livetv_recording_login_saved",
            fallback: "%1$s on %2$s · checked %3$s",
            login.username,
            LiveTVGlassDvr.displayHostPort(login.serverUrl),
            LiveTVGlassDvr.formatTime(epochMs: login.verifiedAtEpochMs, nowEpochMs: Int64(Date().timeIntervalSince1970 * 1000))
        )
    }

    private var folderSubtitle: String {
        let first: String
        if model.folderLoading {
            first = L10n.string("livetv_recording_folder_loading", fallback: "Reading…")
        } else if let error = model.folderError {
            first = error.message
        } else if let folder = model.folder {
            first = folder
        } else {
            first = L10n.string("livetv_recording_folder_unknown", fallback: "Not known yet: no recording has a file yet")
        }
        return first + "\n" + L10n.string(
            "livetv_recording_free_space_unavailable",
            fallback: "Free space: not available (Dispatcharr's API does not report it)"
        )
    }

    private func line(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.appFont(size: 18, weight: .medium))
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Login form

/// Android `LiveTvRecordingLoginDialog` (`:465-505`): server, username, password (always starts empty), the error
/// line, Cancel (ignored while checking) and "Check and save" (dimmed unless it can act, C0014).
struct LiveTVGlassRecordingLoginDialog: View {
    @ObservedObject var model: LiveTVGlassRecordingSettingsModel

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case server, username, password, cancel, save
    }

    @FocusState private var focus: Field?

    var body: some View {
        let form = model.form
        LiveTVGlassReminderDialogShell(title: LiveTVGlassRecordingText.loginTitle, subtitle: "") {
            TextField(
                L10n.string(
                    "livetv_recording_server_address",
                    fallback: "Dispatcharr server address (e.g. 192.168.1.100:9191)"
                ),
                text: binding(\.serverAddress)
            )
            .font(T.bodyMedium)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .focused($focus, equals: .server)
            TextField(
                L10n.string("livetv_recording_username", fallback: "Dispatcharr Admin username"),
                text: binding(\.username)
            )
            .font(T.bodyMedium)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .textContentType(.username)
            .focused($focus, equals: .username)
            SecureField(
                L10n.string("livetv_recording_password", fallback: "Dispatcharr Admin password"),
                text: binding(\.password)
            )
            .font(T.bodyMedium)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .textContentType(.password)
            .focused($focus, equals: .password)
            if let error = form?.error {
                Text(error.message)
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: T.spacingSM) {
                rowButton(LiveTVGlassRecordingText.cancel, field: .cancel) {
                    model.dismissForm()
                }
                .opacity(form?.checking == true ? 0.5 : 1)
                rowButton(
                    form?.checking == true
                        ? L10n.string("livetv_recording_checking", fallback: "Checking…")
                        : L10n.string("livetv_recording_check_save", fallback: "Check and save"),
                    field: .save
                ) {
                    model.checkAndSave()
                }
                // Dimmed, not `.disabled`: a disabled button drops focus on tvOS (C0014).
                .opacity(form?.canCheck == true ? 1 : 0.5)
            }
        }
        .onAppear { DispatchQueue.main.async { focus = .server } }
        .onExitCommand { model.dismissForm() }
    }

    /// A field of the open form; typing clears the error line (Android `updateForm { ... error = null }`).
    private func binding(_ keyPath: WritableKeyPath<LiveTVGlassRecordingLoginForm, String>) -> Binding<String> {
        Binding(
            get: { model.form?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var form = model.form, form[keyPath: keyPath] != value else { return }
                form[keyPath: keyPath] = value
                form.error = nil
                model.form = form
            }
        )
    }

    private func rowButton(_ title: String, field: Field, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focus, equals: field)
    }
}

// MARK: - Auto-delete picker

/// Android `LiveTvAutoDeletePickerDialog` (`:364-388`): Keep forever, Keep N days, Keep newest N per show; "Current" on
/// the saved one. Scrolls; Menu closes it.
struct LiveTVGlassAutoDeletePickerDialog: View {
    @ObservedObject var model: LiveTVGlassRecordingSettingsModel

    private typealias T = LiveTVGlassTokens

    @FocusState private var focused: String?

    private static let choices: [LiveTVGlassDvrAutoDeleteRule] =
        [.keepForever]
            + LiveTVGlassDvrAutoDeleteRule.dayChoices.map { LiveTVGlassDvrAutoDeleteRule.keepDays($0) }
            + LiveTVGlassDvrAutoDeleteRule.countChoices.map { LiveTVGlassDvrAutoDeleteRule.keepNewestPerShow($0) }

    var body: some View {
        let current = model.autoDeleteRule
        LiveTVGlassReminderDialogShell(
            title: LiveTVGlassRecordingText.autoDeleteTitle,
            subtitle: L10n.string(
                "livetv_recording_auto_delete_help",
                fallback: "Applied by this app when Live TV or Library → Recordings opens. Only finished recordings are ever deleted, from Dispatcharr, file included."
            )
        ) {
            ScrollView {
                VStack(spacing: T.spacingXS) {
                    ForEach(Self.choices, id: \.encoded) { rule in
                        Button {
                            model.chooseRule(rule)
                        } label: {
                            HStack(spacing: T.spacingSM) {
                                Text(LiveTVGlassRecordingText.rule(rule))
                                    .font(T.bodyMedium)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if rule == current {
                                    Text(L10n.string("livetv_recording_auto_delete_current", fallback: "Current"))
                                        .font(T.labelLarge)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, T.spacingSM)
                            .padding(.vertical, T.spacingSM)
                        }
                        .buttonStyle(LiveTVGlassPickerRowStyle(selected: rule == current))
                        .focused($focused, equals: rule.encoded)
                    }
                }
                .padding(T.spacingXS)
            }
            .frame(maxHeight: 480)
        }
        .onAppear {
            let target = current.encoded
            DispatchQueue.main.async { focused = target }
        }
        .onExitCommand { model.dismissAutoDeletePicker() }
    }
}

// MARK: - Auto-delete confirm

/// Android `LiveTvAutoDeleteConfirmDialog` (`:390-463`): counts first, then names up to five recordings it would delete
/// now ("and N more"); Cancel (ignored while applying) / "Turn on" (acts only with a preview, not while applying).
struct LiveTVGlassAutoDeleteConfirmDialog: View {
    @ObservedObject var model: LiveTVGlassRecordingSettingsModel

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case cancel, turnOn
    }

    @FocusState private var focus: Field?

    var body: some View {
        let rule = model.pendingRule ?? .keepForever
        let preview = model.pendingPreview
        let applying = model.applyingRule
        LiveTVGlassReminderDialogShell(
            title: L10n.format(
                "livetv_recording_auto_delete_confirm_title",
                fallback: "Turn on \"%1$s\"?",
                LiveTVGlassRecordingText.rule(rule)
            ),
            subtitle: preview.map {
                L10n.format(
                    "livetv_recording_auto_delete_confirm_message",
                    fallback: "%1$d recordings would be deleted from Dispatcharr now, files included, and more later as they age. This cannot be undone.",
                    $0.total
                )
            } ?? L10n.string("livetv_recording_auto_delete_counting", fallback: "Counting recordings…")
        ) {
            if let preview {
                let nowEpochMs = Int64(Date().timeIntervalSince1970 * 1000)
                ForEach(preview.shown, id: \.id) { recording in
                    Text(L10n.format(
                        "livetv_recording_auto_delete_item",
                        fallback: "%1$s · %2$s",
                        title(recording),
                        LiveTVGlassDvr.formatTime(epochMs: recording.startEpochMs, nowEpochMs: nowEpochMs)
                    ))
                    .font(T.bodySmall)
                    .foregroundColor(T.content)
                    .lineLimit(1)
                }
                if preview.moreCount > 0 {
                    Text(L10n.format("livetv_recording_auto_delete_more", fallback: "and %1$d more", preview.moreCount))
                        .font(T.bodySmall)
                        .foregroundColor(T.mutedContent)
                }
            }
            HStack(spacing: T.spacingSM) {
                rowButton(LiveTVGlassRecordingText.cancel, field: .cancel) {
                    model.cancelRule()
                }
                .opacity(applying ? 0.5 : 1)
                rowButton(
                    applying
                        ? L10n.string("livetv_recording_auto_delete_applying", fallback: "Deleting…")
                        : L10n.string("livetv_recording_auto_delete_turn_on", fallback: "Turn on"),
                    field: .turnOn
                ) {
                    model.confirmRule()
                }
                // Dimmed, not `.disabled` (C0014).
                .opacity(!applying && preview != nil ? 1 : 0.5)
            }
        }
        .onAppear { DispatchQueue.main.async { focus = .cancel } }
        .onExitCommand { model.cancelRule() }
    }

    private func title(_ recording: LiveTVGlassDvrRecording) -> String {
        if let title = recording.title, !LiveTVGlassRecordingLoginForm.isBlank(title) { return title }
        return L10n.string("livetv_recording_auto_delete_untitled", fallback: "Untitled recording")
    }

    private func rowButton(_ title: String, field: Field, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focus, equals: field)
    }
}
