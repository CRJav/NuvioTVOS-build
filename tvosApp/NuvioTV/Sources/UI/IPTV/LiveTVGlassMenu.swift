import SwiftUI
import UIKit

/// The glass Live TV channel menu (generation 2.2), Android LiveTvChannelMenu.kt: the glass menu panel
/// (LiveTvGlassMenuPanel :147-236) with the root rows, the "Add to Group ›" picker, the "New Group…" form
/// and the "Edit…" form. Every action writes through `LiveTVGlassModel`, so the guide, Favorites and Recent
/// update at once. Also the window-level held-Select opener. Drawn by `LiveTVGlassScreen` over everything,
/// which disables the layers and any open panel under it and returns focus to the opener when it closes.
/// Also (2.2 T4) the group, folder and Recently Watched menus (`LiveTVGlassListMenu`), drawn the same way.

extension LiveTVGlassTokens {
    /// Android LiveTvGlassTokens.kt:74 channelMenuWidth 360dp.
    static let channelMenuWidth: CGFloat = 720
    /// Android LiveTvChannelMenu.kt:287 group list heightIn(max = 280.dp).
    static let channelMenuGroupListMaxHeight: CGFloat = 560
    /// Android LiveTvChannelMenu.kt:434 guide-data match list heightIn(max = 160.dp).
    static let channelMenuDonorListMaxHeight: CGFloat = 320
    /// Android Type.kt:137-141 labelMedium 12sp medium (the "Guide data source" label, LiveTvChannelMenu.kt:405).
    static let channelMenuLabelFont = Font.system(size: 24, weight: .medium)
}

// MARK: - Channel menu

/// Android LiveTvGlassMenuPanel (LiveTvChannelMenu.kt:147-236): the panel shell's look sized to its
/// content, 720 pt wide; the channel's name as the heading; the first row of each mode focused.
/// Back goes from a submenu to its parent (new group to the picker, picker and edit to the root), then closes.
struct LiveTVGlassChannelMenu: View {
    @ObservedObject var model: LiveTVGlassModel
    let channel: IPTVBaseChannel
    /// "Remove from Recently Watched" is offered: opened from a guide row while Recent is shown (Android :271-279).
    let showsRemoveRecent: Bool
    /// False while the Select press that opened the menu is still down: rows ignore Select until it ends
    /// (Android channelMenuKeyGate, :147-156, :218-228).
    let acceptsSelect: Bool
    /// Closes the menu; the screen returns focus to the opener.
    let onClose: () -> Void
    /// "Add to Multiview" (2.4 T3): the row is shown when set; the screen closes the menu itself.
    let onAddToMultiview: (() -> Void)?
    /// "Start Recording ›" (2.4 T9): the row is shown when set (recordable, not from filler); the screen closes the menu
    /// and opens the record menu.
    var onStartRecording: (() -> Void)? = nil

    private enum Mode {
        case root, groupPicker, newGroup, edit
    }

    private enum Row: Hashable {
        case favorite, addToGroup, startRecording, addToMultiview, removeRecent, edit, hide
        case back, group(String), newGroup
        case groupName, create
        case editName, useProvider, donorSearch, donor(String), save
    }

    private typealias T = LiveTVGlassTokens

    @State private var mode: Mode = .root
    @FocusState private var focusedRow: Row?
    @State private var newGroupName = ""
    @State private var newGroupFailed = false
    @State private var editName = ""
    @State private var donorQuery = ""
    @State private var donors: [IPTVBaseChannel] = []
    @State private var selectedDonor: IPTVBaseChannel?
    @State private var useProviderData = false
    /// The override saved before this edit (Android editSeededCustomEpgId).
    @State private var seededEpgID: String?
    /// The seeded override's channel name, or its raw id when no listed channel has it (read once per edit).
    @State private var seededEpgLabel: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: model.displayName(channel))
            content
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .onAppear { focusFirstRow() }
        .onChange(of: mode) { _, _ in focusFirstRow() }
        .onExitCommand { back() }
        .testModeFocus(testFocus)
    }

    /// 2.4 T99: the focused row's name for Test Mode's state line.
    private var testFocus: TestModeFocus? {
        guard let row = focusedRow else { return nil }
        switch row {
        case .favorite: return TestModeFocus("menu.favorite")
        case .addToGroup: return TestModeFocus("menu.addToGroup")
        case .startRecording: return TestModeFocus("menu.startRecording")
        case .addToMultiview: return TestModeFocus("menu.addToMultiview")
        case .removeRecent: return TestModeFocus("menu.removeRecent")
        case .edit: return TestModeFocus("menu.edit")
        case .hide: return TestModeFocus("menu.hide")
        case .back: return TestModeFocus("menu.back")
        case .group(let id):
            return model.groups.firstIndex { $0.id == id }.map { TestModeFocus("menu.group", $0 + 1) }
        case .newGroup: return TestModeFocus("menu.newGroup")
        case .groupName: return TestModeFocus("menu.groupName")
        case .create: return TestModeFocus("menu.create")
        case .editName: return TestModeFocus("menu.editName")
        case .useProvider: return TestModeFocus("menu.useProvider")
        case .donorSearch: return TestModeFocus("menu.donorSearch")
        case .donor(let id):
            return donors.firstIndex { $0.id == id }.map { TestModeFocus("menu.donor", $0 + 1) }
        case .save: return TestModeFocus("menu.save")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .root:
            rootRows
        case .groupPicker:
            groupPicker
        case .newGroup:
            newGroupForm
        case .edit:
            editForm
        }
    }

    // MARK: Root (Android :239-280)

    private var isFavorite: Bool {
        model.favorites.contains(model.favoriteKeys[channel.id] ?? channel.id)
    }

    private var rootRows: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            row(
                isFavorite
                    ? L10n.string("livetv_menu_remove_favourite", fallback: "Remove from Favorites")
                    : L10n.string("livetv_menu_add_favourite", fallback: "Add to Favorites"),
                id: .favorite
            ) {
                model.toggleFavorite(channelID: channel.id)
            }
            row(L10n.string("livetv_menu_add_to_group", fallback: "Add to Group ›"), id: .addToGroup) {
                mode = .groupPicker
            }
            // Android :257-259 "Start Recording ›" (2.4 T9): shown when the host can record this channel.
            if let onStartRecording {
                row(L10n.string("livetv_menu_start_recording", fallback: "Start Recording ›"), id: .startRecording) {
                    onStartRecording()
                }
            }
            // Android :263-269 "Add to Multiview" (2.4 T3): shown when the host opens Multiview.
            if let onAddToMultiview {
                row(L10n.string("livetv_menu_add_to_multiview", fallback: "Add to Multiview"), id: .addToMultiview) {
                    onAddToMultiview()
                }
            }
            if showsRemoveRecent {
                row(
                    L10n.string("livetv_menu_remove_recently_watched", fallback: "Remove from Recently Watched"),
                    id: .removeRecent
                ) {
                    // Android LiveTvViewModel.kt:3009-3016: removes and closes.
                    model.removeRecent(channelID: channel.id)
                    onClose()
                }
            }
            row(L10n.string("livetv_menu_edit", fallback: "Edit…"), id: .edit) {
                openEdit()
            }
            row(L10n.string("livetv_menu_hide_channel", fallback: "Hide Channel"), id: .hide, color: T.error) {
                // Android LiveTvViewModel.kt:2992-2999: no confirmation; hides and closes.
                model.setHidden(true, channelID: channel.id)
                onClose()
            }
        }
    }

    // MARK: Group picker (Android :283-348)

    private var groupPicker: some View {
        let memberIDs = Set(model.groupIDs(containing: channel.id))
        return VStack(alignment: .leading, spacing: T.spacingSM) {
            row(L10n.string("livetv_menu_back", fallback: "← Back"), id: .back) {
                mode = .root
            }
            LiveTVGlassMenuList(maxHeight: T.channelMenuGroupListMaxHeight) {
                ForEach(model.groups) { group in
                    row(group.name, id: .group(group.id), trailing: memberIDs.contains(group.id) ? "✓" : nil) {
                        // The toggle stays in the picker (Android LiveTvViewModel.kt:2705-2715).
                        model.toggleGroupMembership(groupID: group.id, channelID: channel.id)
                    }
                }
                row(L10n.string("livetv_menu_new_group", fallback: "New Group…"), id: .newGroup) {
                    newGroupName = ""
                    newGroupFailed = false
                    mode = .newGroup
                }
            }
        }
    }

    // MARK: New group (Android :351-391)

    private var newGroupForm: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            TextField(L10n.string("livetv_menu_new_group_placeholder", fallback: "Group name"), text: $newGroupName)
                .font(T.bodyMedium)
                .focused($focusedRow, equals: .groupName)
                .onSubmit { createGroup() }
            if newGroupFailed {
                Text(L10n.string("livetv_menu_new_group_error", fallback: "Could not create the group. Try again."))
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
            }
            HStack(spacing: T.spacingSM) {
                row(L10n.string("livetv_menu_back", fallback: "← Back"), id: .back) {
                    mode = .groupPicker
                }
                row(L10n.string("livetv_menu_create_group", fallback: "Create"), id: .create) {
                    createGroup()
                }
            }
        }
    }

    /// Android LiveTvViewModel.kt:2736-2783: an empty name does nothing; create, add the channel, back to the picker.
    private func createGroup() {
        let name = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard let groupID = model.createGroup(name: name) else {
            newGroupFailed = true
            return
        }
        model.toggleGroupMembership(groupID: groupID, channelID: channel.id)
        newGroupName = ""
        newGroupFailed = false
        mode = .groupPicker
    }

    // MARK: Edit (Android :394-453, LiveTvViewModel.kt:2900-2990)

    private func openEdit() {
        editName = channel.name
        donorQuery = ""
        donors = []
        selectedDonor = nil
        useProviderData = false
        let seeded = model.guideSource(channelID: channel.id)
        seededEpgID = seeded
        seededEpgLabel = seeded.map { model.guideDonorName(epgID: $0) ?? $0 }
        mode = .edit
    }

    /// Android :411-416: none after "Use provider's", else the donor picked now, else the saved override
    /// by its channel's name, or by the raw id when no listed channel has it.
    private var effectiveDonorLabel: String? {
        if useProviderData { return nil }
        if let selectedDonor { return selectedDonor.name }
        return seededEpgLabel
    }

    private var editForm: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            TextField(L10n.string("livetv_menu_edit_name_placeholder", fallback: "Channel name"), text: $editName)
                .font(T.bodyMedium)
                .focused($focusedRow, equals: .editName)
            Text(L10n.string("livetv_menu_edit_epg_label", fallback: "Guide data source"))
                .font(T.channelMenuLabelFont)
                .foregroundColor(T.mutedContent)
            if let donorLabel = effectiveDonorLabel {
                Text(L10n.format("livetv_menu_edit_epg_selected", fallback: "Using guide data from: %1$s", donorLabel))
                    .font(T.bodySmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            row(L10n.string("livetv_menu_edit_use_provider_data", fallback: "Use provider's guide data"), id: .useProvider) {
                selectedDonor = nil
                useProviderData = true
                donorQuery = ""
                donors = []
            }
            TextField(
                L10n.string("livetv_menu_edit_epg_search_placeholder", fallback: "Search for a channel's guide data to use instead"),
                text: $donorQuery
            )
            .font(T.bodyMedium)
            .focused($focusedRow, equals: .donorSearch)
            .onChange(of: donorQuery) { _, query in
                donors = model.guideDonors(for: channel, matching: query)
            }
            if !donorQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                LiveTVGlassMenuList(maxHeight: T.channelMenuDonorListMaxHeight) {
                    ForEach(donors) { donor in
                        row(donor.name, id: .donor(donor.id)) {
                            // Android LiveTvViewModel.kt:2950-2961: the list closes with the choice; Save is next.
                            selectedDonor = donor
                            useProviderData = false
                            donorQuery = ""
                            donors = []
                            DispatchQueue.main.async { focusedRow = .save }
                        }
                    }
                }
            }
            HStack(spacing: T.spacingSM) {
                row(L10n.string("livetv_menu_back", fallback: "← Back"), id: .back) {
                    mode = .root
                }
                row(L10n.string("livetv_save", fallback: "Save"), id: .save) {
                    saveEdit()
                }
            }
        }
    }

    /// Android LiveTvViewModel.kt:2977-2990: the name (only when changed: a rename rebuilds the lineup; empty
    /// restores the original), then the guide source (none, the donor's, or the saved one); closes the menu.
    private func saveEdit() {
        let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name != channel.name {
            model.rename(channelID: channel.id, to: name.isEmpty ? nil : name)
        }
        let epgID: String?
        if useProviderData {
            epgID = nil
        } else if let selectedDonor {
            epgID = model.guideDonorID(for: selectedDonor)
        } else {
            epgID = seededEpgID
        }
        model.setGuideSource(channelID: channel.id, epgID: epgID)
        onClose()
    }

    // MARK: Rows, focus, Back

    /// Android ChannelMenuRow (:816-847): a dense picker row, titleSmall, padding md/sm; `color` while unfocused.
    private func row(
        _ text: String,
        id: Row,
        color: Color? = nil,
        trailing: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard acceptsSelect else { return }
            action()
        } label: {
            LiveTVGlassMenuRowLabel(text: text, color: color, trailing: trailing)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: id)
    }

    /// Android :188, :208-213: the first row of the panel shown, again after each mode change.
    private func focusFirstRow() {
        let target: Row
        switch mode {
        case .root:
            target = .favorite
        case .groupPicker:
            target = .back
        case .newGroup:
            target = .groupName
        case .edit:
            target = .editName
        }
        DispatchQueue.main.async { focusedRow = target }
    }

    private func back() {
        switch mode {
        case .root:
            onClose()
        case .groupPicker, .edit:
            mode = .root
        case .newGroup:
            mode = .groupPicker
        }
    }
}

// MARK: - Group, folder and Recently Watched menus

/// What a group, folder or Recently Watched menu is for (2.2 T4), or a provider menu (2.2 T6,
/// drawn by `LiveTVGlassProviderMenu`, never by `LiveTVGlassListMenu`).
enum LiveTVGlassListMenuKind: Hashable {
    case group(id: String)
    case folder(sourceID: UUID, folderID: String)
    case recent
    case provider(sourceID: UUID)
}

/// Android's group menu (LiveTvChannelMenu.kt:465-536; delete confirm LiveTvScreen.kt:804-839), folder menu
/// (:544-557) and Recently Watched menu (:568-615), in the channel menu's glass shell and rows. A lock row
/// hands its action to the screen (`onLockAction`), which closes this menu and asks for the PIN.
/// Back goes from the rename form or a confirm to the root, then closes.
struct LiveTVGlassListMenu: View {
    @ObservedObject var model: LiveTVGlassModel
    let kind: LiveTVGlassListMenuKind
    /// The group's or folder's name when the menu opened; the heading if it is no longer listed.
    let title: String
    /// False while the Select press that opened the menu is still down (as the channel menu).
    let acceptsSelect: Bool
    let onLockAction: (LiveTVGlassLockAction) -> Void
    /// Closes the menu; the screen (or the dropdown) returns focus to the opener.
    let onClose: () -> Void

    private enum Mode {
        case root, rename, confirm
    }

    private enum Row: Hashable {
        case rename, lock, delete, clear
        case renameName, back, save
        case cancel, confirm
    }

    private typealias T = LiveTVGlassTokens

    @State private var mode: Mode = .root
    @FocusState private var focusedRow: Row?
    @State private var renameName = ""
    @State private var renameFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: heading)
            content
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .onAppear { focusFirstRow() }
        .onChange(of: mode) { _, _ in focusFirstRow() }
        .onExitCommand { back() }
    }

    private var group: LiveTVGlassModel.Group? {
        guard case .group(let id) = kind else { return nil }
        return model.groups.first(where: { $0.id == id })
    }

    /// Android: the group's name, the folder's name, "Recently Watched" (LiveTvChannelMenu.kt:467, :545, :569).
    private var heading: String {
        switch kind {
        case .group:
            return group?.name ?? title
        case .folder, .provider:
            return title
        case .recent:
            return L10n.string("livetv_row_recently_watched", fallback: "Recently Watched")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .root:
            rootRows
        case .rename:
            renameForm
        case .confirm:
            confirmRows
        }
    }

    @ViewBuilder
    private var rootRows: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            switch kind {
            case .group(let id):
                // Android :483-497.
                row(L10n.string("livetv_group_menu_rename", fallback: "Rename"), id: .rename) {
                    renameName = group?.name ?? title
                    renameFailed = false
                    mode = .rename
                }
                let locked = group?.isLocked ?? false
                row(
                    locked
                        ? L10n.string("livetv_group_menu_unlock", fallback: "Unlock group")
                        : L10n.string("livetv_group_menu_lock", fallback: "Lock group"),
                    id: .lock
                ) {
                    onLockAction(.lockGroup(id: id, lock: !locked))
                }
                row(L10n.string("livetv_group_menu_delete", fallback: "Delete"), id: .delete, color: T.error) {
                    mode = .confirm
                }
            case .folder(let sourceID, let folderID):
                // Android :547-553: the one row.
                let locked = model.isFolderLocked(sourceID: sourceID, folderID: folderID)
                row(
                    locked
                        ? L10n.string("livetv_folder_menu_unlock", fallback: "Unlock folder")
                        : L10n.string("livetv_folder_menu_lock", fallback: "Lock folder"),
                    id: .lock
                ) {
                    onLockAction(.lockFolder(sourceID: sourceID, folderID: folderID, lock: !locked))
                }
            case .recent:
                // Android :589-593.
                row(
                    L10n.string("livetv_recently_watched_menu_clear", fallback: "Clear Recently Watched"),
                    id: .clear,
                    color: T.error
                ) {
                    mode = .confirm
                }
            case .provider:
                // Drawn by LiveTVGlassProviderMenu (2.2 T6).
                EmptyView()
            }
        }
    }

    // MARK: Rename (Android :511-536, LiveTvViewModel.kt:2833-2860)

    private var renameForm: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            TextField(L10n.string("livetv_menu_new_group_placeholder", fallback: "Group name"), text: $renameName)
                .font(T.bodyMedium)
                .focused($focusedRow, equals: .renameName)
                .onSubmit { saveRename() }
            if renameFailed {
                Text(L10n.string("livetv_group_rename_error", fallback: "Could not rename the group. Try again."))
                    .font(T.bodySmall)
                    .foregroundColor(T.error)
            }
            HStack(spacing: T.spacingSM) {
                row(L10n.string("livetv_menu_back", fallback: "← Back"), id: .back) {
                    mode = .root
                }
                row(L10n.string("action_save", fallback: "Save"), id: .save) {
                    saveRename()
                }
            }
        }
    }

    /// An empty name does nothing; a saved rename closes the menu; a failed one shows the error line.
    private func saveRename() {
        let name = renameName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, case .group(let id) = kind else { return }
        if model.renameGroup(id: id, to: name) {
            onClose()
        } else {
            renameFailed = true
        }
    }

    // MARK: Confirms (group delete LiveTvScreen.kt:804-839; clear Recent LiveTvChannelMenu.kt:596-612)

    @ViewBuilder
    private var confirmRows: some View {
        VStack(alignment: .leading, spacing: T.spacingSM) {
            switch kind {
            case .group(let id):
                Text(L10n.format("livetv_group_delete_title", fallback: "Delete %1$s?", heading))
                    .font(T.titleSmall)
                    .foregroundColor(T.content)
                confirmSubtitle(L10n.string("livetv_group_delete_subtitle", fallback: "Channels stay in their lineups."))
                HStack(spacing: T.spacingSM) {
                    row(L10n.string("action_cancel", fallback: "Cancel"), id: .cancel) {
                        mode = .root
                    }
                    row(L10n.string("action_delete", fallback: "Delete"), id: .confirm) {
                        model.deleteGroup(id: id)
                        onClose()
                    }
                }
            case .recent:
                confirmSubtitle(L10n.string(
                    "livetv_recently_watched_menu_confirm_subtitle",
                    fallback: "Removes every channel from Recently Watched."
                ))
                HStack(spacing: T.spacingSM) {
                    row(L10n.string("action_cancel", fallback: "Cancel"), id: .cancel) {
                        mode = .root
                    }
                    row(
                        L10n.string("livetv_recently_watched_menu_clear_confirm", fallback: "Clear"),
                        id: .confirm,
                        color: T.error
                    ) {
                        model.clearRecents()
                        onClose()
                    }
                }
            case .folder, .provider:
                EmptyView()
            }
        }
    }

    private func confirmSubtitle(_ text: String) -> some View {
        Text(text)
            .font(T.bodySmall)
            .foregroundColor(T.mutedContent)
    }

    // MARK: Rows, focus, Back

    /// As the channel menu's rows (Android ChannelMenuRow :816-847).
    private func row(
        _ text: String,
        id: Row,
        color: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard acceptsSelect else { return }
            action()
        } label: {
            LiveTVGlassMenuRowLabel(text: text, color: color, trailing: nil)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: id)
    }

    /// The first row of the mode shown; a confirm focuses "Cancel" (Android LiveTvScreen.kt:815-819).
    private func focusFirstRow() {
        let target: Row
        switch mode {
        case .root:
            switch kind {
            case .group:
                target = .rename
            case .folder, .provider:
                target = .lock
            case .recent:
                target = .clear
            }
        case .rename:
            target = .renameName
        case .confirm:
            target = .cancel
        }
        DispatchQueue.main.async { focusedRow = target }
    }

    private func back() {
        switch mode {
        case .root:
            onClose()
        case .rename, .confirm:
            mode = .root
        }
    }
}

/// A menu row's text (and the group picker's "✓"), Android ChannelMenuRow / GroupPickerRow (:310-348):
/// `color` (Hide Channel's red) while unfocused, the row's content colour when focused.
/// Internal for the provider menu (2.2 T6, LiveTVGlassRefresh.swift).
struct LiveTVGlassMenuRowLabel: View {
    let text: String
    let color: Color?
    let trailing: String?
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        HStack(spacing: T.spacingSM) {
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let trailing {
                Text(trailing)
                    .font(T.titleSmall)
                    .lineLimit(1)
            }
        }
        .foregroundColor(isFocused ? T.content : (color ?? T.content))
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
    }
}

/// A list as tall as its rows up to `maxHeight`, then scrolling (Android LazyColumn heightIn(max), spacing xs).
private struct LiveTVGlassMenuList<Content: View>: View {
    let maxHeight: CGFloat
    let content: Content

    private typealias T = LiveTVGlassTokens

    @State private var contentHeight: CGFloat = 0

    init(maxHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.maxHeight = maxHeight
        self.content = content()
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: T.spacingXS) {
                content
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                contentHeight = height
            }
        }
        .frame(height: min(contentHeight, maxHeight))
    }
}

// MARK: - Held Select (the channel menu's opener, Android onLongPress)

/// Held Select on the window, the repo's pattern (IPTVMultiviewView.swift:1310-1312, 0.45 s). Begins only
/// when `shouldBeginHandler` allows it; a short Select still reaches the focused Button, and once it
/// begins the press is cancelled for the views (`cancelsTouchesInView`). Touches are not tracked.
final class LiveTVGlassHeldSelectRecognizer: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    static let holdDuration: TimeInterval = 0.45

    var shouldBeginHandler: () -> Bool = { false }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedTouchTypes = []
        allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        minimumPressDuration = Self.holdDuration
        delegate = self
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        shouldBeginHandler()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Zero-size host that installs `LiveTVGlassHeldSelectRecognizer` on its window: `onBegan` when a hold
/// begins (only if `shouldBegin`), `onEnded` when that press ends or is cancelled.
struct LiveTVGlassHeldSelectInstaller: UIViewRepresentable {
    let shouldBegin: () -> Bool
    let onBegan: () -> Void
    let onEnded: () -> Void

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        apply(to: view)
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        apply(to: uiView)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: ()) {
        uiView.uninstall()
    }

    private func apply(to view: HostView) {
        view.shouldBegin = shouldBegin
        view.onBegan = onBegan
        view.onEnded = onEnded
    }

    final class HostView: UIView {
        var shouldBegin: () -> Bool = { false }
        var onBegan: () -> Void = {}
        var onEnded: () -> Void = {}
        private let recognizer = LiveTVGlassHeldSelectRecognizer(target: nil, action: nil)
        private weak var installedWindow: UIWindow?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            recognizer.addTarget(self, action: #selector(handle(_:)))
            recognizer.shouldBeginHandler = { [weak self] in
                self?.shouldBegin() ?? false
            }
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not used")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard installedWindow !== window else { return }
            uninstall()
            if let window {
                window.addGestureRecognizer(recognizer)
                installedWindow = window
            }
        }

        func uninstall() {
            installedWindow?.removeGestureRecognizer(recognizer)
            installedWindow = nil
        }

        @objc private func handle(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began:
                onBegan()
            case .ended, .cancelled:
                onEnded()
            default:
                break
            }
        }
    }
}
