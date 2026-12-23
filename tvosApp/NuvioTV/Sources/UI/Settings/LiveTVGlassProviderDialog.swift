import SwiftUI

/// Settings > Live TV "Add provider" / "Edit" (2.2.1 T5): Android LiveTvProviderEditDialog
/// (LiveTvProviderCardsSettingsScreen.kt:582-691) with LiveTvProviderCardsViewModel's seeding (beginEdit :228-245) and
/// password rule (sanitizePasswordFieldInput :40-60, saveEdit :262). Name, the Xtream / M3U pills, the kind's fields,
/// the error line, Cancel and Save. tvOS-only: the chosen pill is drawn selected. Text entry is the system keyboard.
/// The page writes on Save; a `.failed` result keeps the dialog open with its text and re-enables Save.
struct LiveTVGlassProviderDialog: View {
    let existing: IPTVSource?
    let onCancel: () -> Void
    let onSave: (LiveTVGlassProviders.Form) -> LiveTVGlassProviders.WriteResult

    /// Android LIVETV_PASSWORD_DISPLAY_PLACEHOLDER: stands in for a saved password, never sent.
    static let passwordPlaceholder = "\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}\u{2022}"

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case name, xtream, m3u, serverURL, username, password, playlistURL, xmltvURL, cancel, save
    }

    private let hasSavedPassword: Bool
    @State private var kind: IPTVSource.Kind
    @State private var name: String
    @State private var serverURL: String
    @State private var username: String
    @State private var password: String
    @State private var playlistURL = ""
    @State private var xmltvURL = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focus: Field?

    init(
        existing: IPTVSource?,
        onCancel: @escaping () -> Void,
        onSave: @escaping (LiveTVGlassProviders.Form) -> LiveTVGlassProviders.WriteResult
    ) {
        self.existing = existing
        self.onCancel = onCancel
        self.onSave = onSave
        let xtream = existing?.kind == .xtream ? existing : nil
        let saved = !(xtream?.password ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        hasSavedPassword = saved
        _kind = State(initialValue: existing?.kind ?? .xtream)
        _name = State(initialValue: existing?.name ?? "")
        _serverURL = State(initialValue: xtream?.playlistURL ?? "")
        _username = State(initialValue: xtream?.username ?? "")
        _password = State(initialValue: saved ? Self.passwordPlaceholder : "")
    }

    /// Android sanitizePasswordFieldInput: only the first change away from the placeholder strips its characters
    /// (dots backspaced leave ""; text typed beside them is kept alone); every other change passes through.
    static func sanitizePasswordFieldInput(previousValue: String, newValue: String, placeholder: String) -> String {
        if previousValue != placeholder || newValue == placeholder { return newValue }
        let placeholderChars = Set(placeholder)
        return String(newValue.filter { !placeholderChars.contains($0) })
    }

    var body: some View {
        LiveTVGlassReminderDialogShell(
            title: existing == nil
                ? L10n.string("livetv_cards_add", fallback: "Add provider")
                : L10n.string("livetv_cards_edit", fallback: "Edit"),
            subtitle: ""
        ) {
            textField(
                L10n.string("livetv_provider_name_placeholder", fallback: "Provider name (e.g. My TV)"),
                text: $name,
                field: .name,
                isURL: false
            )
            HStack(spacing: T.spacingSM) {
                kindPill(L10n.string("livetv_provider_type_xtream", fallback: "Xtream Codes"), kind: .xtream, field: .xtream)
                kindPill(L10n.string("livetv_provider_type_m3u", fallback: "M3U address"), kind: .m3u, field: .m3u)
            }
            if kind == .xtream {
                textField(
                    L10n.string("livetv_server_url_placeholder", fallback: "Server URL (e.g. http://192.168.1.100:9191)"),
                    text: $serverURL,
                    field: .serverURL,
                    isURL: true
                )
                textField(
                    L10n.string("livetv_username_placeholder", fallback: "Username"),
                    text: $username,
                    field: .username,
                    isURL: false
                )
                .textContentType(.username)
                SecureField(
                    hasSavedPassword
                        ? L10n.string(
                            "livetv_cards_password_keep_placeholder",
                            fallback: "Password (leave blank to keep the saved one)"
                        )
                        : L10n.string("livetv_password_placeholder", fallback: "Password"),
                    text: $password
                )
                .font(T.bodyMedium)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .textContentType(.password)
                .focused($focus, equals: .password)
                .onChange(of: password) { oldValue, newValue in
                    let sanitized = Self.sanitizePasswordFieldInput(
                        previousValue: oldValue,
                        newValue: newValue,
                        placeholder: Self.passwordPlaceholder
                    )
                    if sanitized != newValue { password = sanitized }
                }
            } else {
                textField(
                    existing == nil
                        ? L10n.string(
                            "livetv_playlist_url_placeholder",
                            fallback: "Playlist URL (e.g. http://192.168.1.100:9191/get.php?…)"
                        )
                        : L10n.string(
                            "livetv_cards_playlist_keep_placeholder",
                            fallback: "Playlist URL (leave blank to keep the saved one)"
                        ),
                    text: $playlistURL,
                    field: .playlistURL,
                    isURL: true
                )
                textField(
                    L10n.string("livetv_xmltv_url_placeholder", fallback: "XMLTV guide URL (optional)"),
                    text: $xmltvURL,
                    field: .xmltvURL,
                    isURL: true
                )
            }
            if let error {
                Text(error)
                    .font(T.bodySmall)
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: T.spacingSM) {
                rowButton(L10n.string("action_cancel", fallback: "Cancel"), field: .cancel) {
                    onCancel()
                }
                rowButton(
                    saving
                        ? L10n.string("livetv_saving", fallback: "Saving…")
                        : L10n.string("livetv_save", fallback: "Save"),
                    field: .save
                ) {
                    save()
                }
                // Dimmed, not `.disabled`: a disabled button drops focus on tvOS (C0014).
                .opacity(saving ? 0.5 : 1)
            }
        }
        .onAppear { DispatchQueue.main.async { focus = .name } }
        .onExitCommand { onCancel() }
    }

    private func textField(_ prompt: String, text: Binding<String>, field: Field, isURL: Bool) -> some View {
        TextField(prompt, text: text)
            .font(T.bodyMedium)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(isURL ? .URL : .default)
            .focused($focus, equals: field)
    }

    private func kindPill(_ title: String, kind pillKind: IPTVSource.Kind, field: Field) -> some View {
        Button {
            kind = pillKind
        } label: {
            Text(title)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: kind == pillKind))
        .focused($focus, equals: field)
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

    /// Android saveEdit: the untouched placeholder is sent as "" (keep the saved password); no other validation.
    private func save() {
        guard !saving else { return }
        saving = true
        error = nil
        let form = LiveTVGlassProviders.Form(
            kind: kind,
            name: name,
            serverURL: serverURL,
            username: username,
            password: password == Self.passwordPlaceholder ? "" : password,
            playlistURL: playlistURL,
            xmltvURL: xmltvURL
        )
        if case .failed(let text) = onSave(form) {
            error = text
            saving = false
        }
    }
}
