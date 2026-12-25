import SwiftUI

/// The glass Live TV lock dialogs (generation 2.2 T4): the PIN prompt (Android LiveTvPinPromptDialog,
/// settings/LiveTvHiddenAndLockSettings.kt:376-448) and the set-PIN dialog shown when no PIN is set yet
/// (LiveTvLockDialog :289-366 with livetv_lock_set_first_subtitle, LiveTvScreen.kt:682-688). The PIN is typed
/// on an on-screen pad: tvOS has no number pad for a secure field and its keyboard is full-screen (R2.2-009),
/// so the pad is the nearest match to Android's number-password box. `LiveTVGlassScreen.requestLockAction`
/// draws them over everything and applies the action through the model.

/// A lock action that asks for the PIN (Android LiveTvLockAction, LiveTvViewModel.kt:3157-3199).
enum LiveTVGlassLockAction: Equatable {
    case lockFolder(sourceID: UUID, folderID: String, lock: Bool)
    case lockGroup(id: String, lock: Bool)
    case showLocked
}

extension LiveTVGlassTokens {
    /// The lock dialogs' width (the channel menu's, wide enough for a three-key pad row).
    static let pinDialogWidth: CGFloat = 720
}

/// The focusable parts of a lock dialog.
private enum LiveTVGlassPinField: Hashable {
    case digit(Int)
    case delete
    case cancel
    case submit
    case remove
}

// MARK: - PIN prompt

/// Android LiveTvPinPromptDialog: "Enter PIN", what the PIN will do, the box, "Wrong PIN" under it, "Cancel"
/// and "OK". The 4th digit submits at once; a wrong or short PIN empties the box and shows "Wrong PIN"
/// (LiveTvViewModel.kt:3201-3225); a new digit clears the line.
struct LiveTVGlassPinPrompt: View {
    let subtitle: String
    let verify: (String) -> Bool
    let onVerified: () -> Void
    let onCancel: () -> Void

    private typealias T = LiveTVGlassTokens

    @State private var pin = ""
    @State private var wrongPin = false
    @FocusState private var focusedField: LiveTVGlassPinField?

    var body: some View {
        LiveTVGlassPinDialogShell(
            title: L10n.string("livetv_pin_prompt_title", fallback: "Enter PIN"),
            subtitle: subtitle
        ) {
            LiveTVGlassPinBox(placeholder: L10n.string("livetv_pin_placeholder", fallback: "4-digit PIN"), digits: pin.count)
            if wrongPin {
                LiveTVGlassPinErrorLine(text: L10n.string("livetv_lock_error_current_pin_wrong", fallback: "Wrong PIN"))
            }
            LiveTVGlassPinPad(focus: $focusedField, onDigit: typeDigit, onDelete: deleteDigit)
            HStack(spacing: T.spacingSM) {
                LiveTVGlassPinButton(text: L10n.string("action_cancel", fallback: "Cancel"), focus: $focusedField, id: .cancel) {
                    onCancel()
                }
                LiveTVGlassPinButton(text: L10n.string("livetv_pin_ok", fallback: "OK"), focus: $focusedField, id: .submit) {
                    submit()
                }
            }
        }
        .onAppear { DispatchQueue.main.async { focusedField = .digit(1) } }
        .onExitCommand { onCancel() }
    }

    private func typeDigit(_ digit: Character) {
        guard pin.count < 4 else { return }
        pin.append(digit)
        wrongPin = false
        if pin.count == 4 { submit() }
    }

    private func deleteDigit() {
        if !pin.isEmpty { pin.removeLast() }
        wrongPin = false
    }

    private func submit() {
        guard LiveTVGlassPin.isValid(pin), verify(pin) else {
            pin = ""
            wrongPin = true
            return
        }
        onVerified()
    }
}

// MARK: - Set-PIN dialog

/// Android LiveTvLockDialog with no PIN set: "Lock", livetv_lock_set_first_subtitle, "No PIN is set yet",
/// "New 4-digit PIN" and "Confirm new PIN" (the pad fills the first, then the second), the mismatch line,
/// "Cancel" and "Set PIN". A saved PIN goes on with the action that asked, without asking for it again
/// (LiveTvViewModel.kt:3233-3237). A mismatch empties both boxes.
struct LiveTVGlassSetPinDialog: View {
    /// Stores the PIN (`model.setPin`); false when nothing was stored.
    let save: (String) -> Bool
    let onSaved: () -> Void
    let onCancel: () -> Void

    private typealias T = LiveTVGlassTokens

    @State private var newPin = ""
    @State private var confirmPin = ""
    @State private var mismatch = false
    @FocusState private var focusedField: LiveTVGlassPinField?

    var body: some View {
        LiveTVGlassPinDialogShell(
            title: L10n.string("livetv_lock_title", fallback: "Lock"),
            subtitle: L10n.string(
                "livetv_lock_set_first_subtitle",
                fallback: "Set a PIN first. It is asked for to lock, unlock and show locked folders and groups."
            )
        ) {
            Text(L10n.string("livetv_lock_status_not_set", fallback: "No PIN is set yet"))
                .font(T.bodySmall)
                .foregroundColor(T.mutedContent)
            LiveTVGlassPinBox(
                placeholder: L10n.string("livetv_lock_new_pin_placeholder", fallback: "New 4-digit PIN"),
                digits: newPin.count,
                active: newPin.count < 4
            )
            LiveTVGlassPinBox(
                placeholder: L10n.string("livetv_lock_confirm_pin_placeholder", fallback: "Confirm new PIN"),
                digits: confirmPin.count,
                active: newPin.count == 4
            )
            if mismatch {
                LiveTVGlassPinErrorLine(text: L10n.string(
                    "livetv_lock_error_pin_mismatch",
                    fallback: "Enter a 4-digit PIN and confirm it the same"
                ))
            }
            LiveTVGlassPinPad(focus: $focusedField, onDigit: typeDigit, onDelete: deleteDigit)
            HStack(spacing: T.spacingSM) {
                LiveTVGlassPinButton(text: L10n.string("action_cancel", fallback: "Cancel"), focus: $focusedField, id: .cancel) {
                    onCancel()
                }
                LiveTVGlassPinButton(text: L10n.string("livetv_lock_set", fallback: "Set PIN"), focus: $focusedField, id: .submit) {
                    savePin()
                }
            }
        }
        .onAppear { DispatchQueue.main.async { focusedField = .digit(1) } }
        .onExitCommand { onCancel() }
    }

    private func typeDigit(_ digit: Character) {
        mismatch = false
        if newPin.count < 4 {
            newPin.append(digit)
        } else if confirmPin.count < 4 {
            confirmPin.append(digit)
            if confirmPin.count == 4 {
                DispatchQueue.main.async { focusedField = .submit }
            }
        }
    }

    private func deleteDigit() {
        mismatch = false
        if !confirmPin.isEmpty {
            confirmPin.removeLast()
        } else if !newPin.isEmpty {
            newPin.removeLast()
        }
    }

    private func savePin() {
        guard LiveTVGlassPin.isValid(newPin), newPin == confirmPin, save(newPin) else {
            newPin = ""
            confirmPin = ""
            mismatch = true
            DispatchQueue.main.async { focusedField = .digit(1) }
            return
        }
        onSaved()
    }
}

// MARK: - Settings Lock dialog

/// Android LiveTvLockDialog as opened from Settings > Live TV's Lock row (LiveTvHiddenAndLockSettings.kt:289-366,
/// view model :186-276): "Lock", the status line, "Current PIN" (only when a PIN is set), "New 4-digit PIN" and
/// "Confirm new PIN" (the pad fills them in that order), the error and message lines, then "Remove PIN" (only when
/// set), "Cancel" and "Change PIN" / "Set PIN". A saved or removed PIN keeps the dialog open in the new state.
/// A mismatch empties the new and confirm boxes (D56). `isPinSet` false and `setPin` false when no store exists.
struct LiveTVGlassLockSettingsDialog: View {
    let isPinSet: () -> Bool
    /// Stores the PIN; false when nothing was stored.
    let setPin: (String) -> Bool
    let verifyPin: (String) -> Bool
    let removePin: () -> Void
    let onCancel: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Line {
        case wrongPin
        case mismatch
        case saved
        case removed
    }

    @State private var pinSet = false
    @State private var currentPin = ""
    @State private var newPin = ""
    @State private var confirmPin = ""
    @State private var error: Line?
    @State private var message: Line?
    @FocusState private var focusedField: LiveTVGlassPinField?

    var body: some View {
        LiveTVGlassPinDialogShell(title: L10n.string("livetv_lock_title", fallback: "Lock"), subtitle: nil) {
            Text(pinSet
                 ? L10n.string("livetv_lock_status_set", fallback: "A PIN is set")
                 : L10n.string("livetv_lock_status_not_set", fallback: "No PIN is set yet"))
                .font(T.bodySmall)
                .foregroundColor(T.mutedContent)
            if pinSet {
                LiveTVGlassPinBox(
                    placeholder: L10n.string("livetv_lock_current_pin_placeholder", fallback: "Current PIN"),
                    digits: currentPin.count,
                    active: currentPin.count < 4
                )
            }
            LiveTVGlassPinBox(
                placeholder: L10n.string("livetv_lock_new_pin_placeholder", fallback: "New 4-digit PIN"),
                digits: newPin.count,
                active: currentFull && newPin.count < 4
            )
            LiveTVGlassPinBox(
                placeholder: L10n.string("livetv_lock_confirm_pin_placeholder", fallback: "Confirm new PIN"),
                digits: confirmPin.count,
                active: currentFull && newPin.count == 4
            )
            if let error {
                LiveTVGlassPinErrorLine(text: error == .wrongPin
                    ? L10n.string("livetv_lock_error_current_pin_wrong", fallback: "Wrong PIN")
                    : L10n.string("livetv_lock_error_pin_mismatch", fallback: "Enter a 4-digit PIN and confirm it the same"))
            }
            if let message {
                Text(message == .saved
                     ? L10n.string("livetv_lock_message_pin_saved", fallback: "PIN saved")
                     : L10n.string("livetv_lock_message_pin_removed", fallback: "PIN removed"))
                    .font(T.bodySmall)
                    .foregroundColor(T.mutedContent)
            }
            LiveTVGlassPinPad(focus: $focusedField, onDigit: typeDigit, onDelete: deleteDigit)
            HStack(spacing: T.spacingSM) {
                if pinSet {
                    LiveTVGlassPinButton(text: L10n.string("livetv_lock_remove", fallback: "Remove PIN"), focus: $focusedField, id: .remove) {
                        removeCurrentPin()
                    }
                }
                LiveTVGlassPinButton(text: L10n.string("action_cancel", fallback: "Cancel"), focus: $focusedField, id: .cancel) {
                    onCancel()
                }
                LiveTVGlassPinButton(
                    text: pinSet
                        ? L10n.string("livetv_lock_change", fallback: "Change PIN")
                        : L10n.string("livetv_lock_set", fallback: "Set PIN"),
                    focus: $focusedField,
                    id: .submit
                ) {
                    savePin()
                }
            }
        }
        .onAppear {
            pinSet = isPinSet()
            DispatchQueue.main.async { focusedField = .digit(1) }
        }
        .onExitCommand { onCancel() }
    }

    /// The current box is full, or not shown.
    private var currentFull: Bool {
        !pinSet || currentPin.count == 4
    }

    private func typeDigit(_ digit: Character) {
        error = nil
        message = nil
        if pinSet && currentPin.count < 4 {
            currentPin.append(digit)
        } else if newPin.count < 4 {
            newPin.append(digit)
        } else if confirmPin.count < 4 {
            confirmPin.append(digit)
            if confirmPin.count == 4 {
                DispatchQueue.main.async { focusedField = .submit }
            }
        }
    }

    private func deleteDigit() {
        error = nil
        message = nil
        if !confirmPin.isEmpty {
            confirmPin.removeLast()
        } else if !newPin.isEmpty {
            newPin.removeLast()
        } else if !currentPin.isEmpty {
            currentPin.removeLast()
        }
    }

    /// Android LiveTvLockViewModel.savePin (:228-245).
    private func savePin() {
        if pinSet {
            guard verifyPin(currentPin) else {
                currentPin = ""
                error = .wrongPin
                DispatchQueue.main.async { focusedField = .digit(1) }
                return
            }
        }
        guard LiveTVGlassPin.isValid(newPin), newPin == confirmPin else {
            newPin = ""
            confirmPin = ""
            error = .mismatch
            DispatchQueue.main.async { focusedField = .digit(1) }
            return
        }
        guard setPin(newPin) else { return }
        clearBoxes()
        message = .saved
        pinSet = isPinSet()
        DispatchQueue.main.async { focusedField = .digit(1) }
    }

    /// Android LiveTvLockViewModel.removePin (:248-258).
    private func removeCurrentPin() {
        guard verifyPin(currentPin) else {
            currentPin = ""
            error = .wrongPin
            DispatchQueue.main.async { focusedField = .digit(1) }
            return
        }
        removePin()
        clearBoxes()
        message = .removed
        pinSet = isPinSet()
        DispatchQueue.main.async { focusedField = .digit(1) }
    }

    private func clearBoxes() {
        currentPin = ""
        newPin = ""
        confirmPin = ""
        error = nil
    }
}

// MARK: - Parts

/// The glass panel shell (as the channel menu) centred by the screen: title, subtitle (none for the Settings
/// Lock dialog), then the content.
private struct LiveTVGlassPinDialogShell<Content: View>: View {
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
            if let subtitle {
                Text(subtitle)
                    .font(T.bodySmall)
                    .foregroundColor(T.mutedContent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(T.spacingMD)
        .frame(width: T.pinDialogWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .testModeBlocksLinks()
    }
}

/// The PIN box: the placeholder while empty, else one dot per digit typed; `active` marks the box the pad fills.
private struct LiveTVGlassPinBox: View {
    let placeholder: String
    let digits: Int
    var active = true

    private typealias T = LiveTVGlassTokens

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
        Text(digits == 0 ? placeholder : Array(repeating: "●", count: digits).joined(separator: " "))
            .font(T.titleSmall)
            .foregroundColor(digits == 0 ? T.mutedContent : T.content)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, T.spacingMD)
            .padding(.vertical, T.spacingSM)
            .background(shape.fill(T.fill))
            .overlay(shape.strokeBorder(
                active ? T.content : T.border,
                lineWidth: active ? T.focusRingWidth : T.borderWidth
            ))
    }
}

private struct LiveTVGlassPinErrorLine: View {
    let text: String

    private typealias T = LiveTVGlassTokens

    var body: some View {
        Text(text)
            .font(T.bodySmall)
            .foregroundColor(T.error)
    }
}

/// The on-screen pad: 1-9 in three rows, then 0 and delete.
private struct LiveTVGlassPinPad: View {
    let focus: FocusState<LiveTVGlassPinField?>.Binding
    let onDigit: (Character) -> Void
    let onDelete: () -> Void

    private typealias T = LiveTVGlassTokens

    private static let rows: [[Int]] = [[1, 2, 3], [4, 5, 6], [7, 8, 9]]

    var body: some View {
        VStack(spacing: T.spacingXS) {
            ForEach(0..<Self.rows.count, id: \.self) { index in
                HStack(spacing: T.spacingXS) {
                    ForEach(Self.rows[index], id: \.self) { digit in
                        key(digit)
                    }
                }
            }
            HStack(spacing: T.spacingXS) {
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                key(0)
                Button {
                    onDelete()
                } label: {
                    Image(systemName: "delete.left")
                        .font(T.titleSmall)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, T.spacingSM)
                }
                .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                .focused(focus, equals: .delete)
            }
        }
    }

    private func key(_ digit: Int) -> some View {
        Button {
            onDigit(Character(String(digit)))
        } label: {
            Text(String(digit))
                .font(T.titleSmall)
                .frame(maxWidth: .infinity)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused(focus, equals: .digit(digit))
    }
}

/// "Cancel", "OK", "Set PIN": a picker row with centred text.
private struct LiveTVGlassPinButton: View {
    let text: String
    let focus: FocusState<LiveTVGlassPinField?>.Binding
    let id: LiveTVGlassPinField
    let action: () -> Void

    private typealias T = LiveTVGlassTokens

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused(focus, equals: id)
    }
}
