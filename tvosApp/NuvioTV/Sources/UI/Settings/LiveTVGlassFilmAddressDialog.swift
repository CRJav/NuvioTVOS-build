import SwiftUI

/// "Movie list address" of a provider's server (2.5 T7, tvOS only: Android has the address in its code). Opened from
/// the provider's card; drawn like `LiveTVGlassRecordingLoginDialog`. A saved address is never shown again, only that
/// one is set. Cancel, "Save" (dimmed while the field is empty, C0014) and, when one is set, "Clear address".
struct LiveTVGlassFilmAddressDialog: View {
    let isSet: Bool
    let onCancel: () -> Void
    /// False when the text is no address; the dialog stays open and says so.
    let onSave: (String) -> Bool
    let onClear: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case address, cancel, save, clear
    }

    @State private var address = ""
    @State private var isInvalid = false
    @FocusState private var focus: Field?

    private var isBlank: Bool { IPTVFilmText.isBlank(address) }

    var body: some View {
        LiveTVGlassReminderDialogShell(
            title: L10n.string("livetv_film_address_title", fallback: "Movie list address"),
            subtitle: isSet
                ? L10n.string(
                    "livetv_film_address_is_set",
                    fallback: "An address is set. Type a new one to replace it, or clear it."
                )
                : L10n.string(
                    "livetv_film_address_help",
                    fallback: "The folder with this server's movie list. Typed once on this Apple TV, for every profile."
                )
        ) {
            TextField(
                L10n.string("livetv_film_address_field", fallback: "Address (e.g. http://192.168.1.100/movies)"),
                text: $address
            )
            .font(T.bodyMedium)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .focused($focus, equals: .address)
            if isInvalid {
                Text(L10n.string("livetv_film_address_invalid", fallback: "Invalid movie list address"))
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: T.spacingSM) {
                rowButton(L10n.string("action_cancel", fallback: "Cancel"), field: .cancel, action: onCancel)
                rowButton(L10n.string("action_save", fallback: "Save"), field: .save) {
                    guard !isBlank else { return }
                    isInvalid = !onSave(address)
                }
                // Dimmed, not `.disabled`: a disabled button drops focus on tvOS (C0014).
                .opacity(isBlank ? 0.5 : 1)
            }
            if isSet {
                rowButton(
                    L10n.string("livetv_film_address_clear", fallback: "Clear address"), field: .clear, action: onClear
                )
            }
        }
        .onChange(of: address) { isInvalid = false }
        .onAppear { DispatchQueue.main.async { focus = .address } }
        .onExitCommand { onCancel() }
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
