import SwiftUI

/// The glass Live TV panels (generation 2): the provider / folder dropdown and the channel search,
/// Android LiveTvGlassScreen.kt:1068-1338 and LiveTvGlassRows.kt. Drawn by `LiveTVGlassScreen` over
/// its other layers, which it disables while a panel is open (Android's panel is a modal dialog).
/// (2.2) A search result opens the channel menu (`LiveTVGlassMenu.swift`) on Play/Pause here and on held
/// Select through the screen's window installer; the panel stays open under the menu and restores its
/// result focus when the menu closes. The dropdown's rows open nothing yet. The heading and the picker
/// row style are shared with the channel menu.

extension LiveTVGlassTokens {
    /// Android LiveTvGlassTokens.kt:70-71 PANEL_WIDTH_FRACTION / PANEL_HEIGHT_FRACTION.
    static let panelWidthFraction: CGFloat = 0.62
    static let panelHeightFraction: CGFloat = 0.76
    /// Android LiveTvGlassScreen.kt:1162 provider column 200dp.
    static let panelProviderColumnWidth: CGFloat = 400
    /// Android LiveTvGlassRows.kt:27 PickerIconSize 20dp.
    static let pickerIconSize: CGFloat = 40
    /// Android GlassControls.kt:44 GlassChipIconSize 16dp (the lock).
    static let chipIconSize: CGFloat = 32
}

// MARK: - Panel shell

/// Android LiveTvGlassPanelShell (LiveTvGlassScreen.kt:1071-1092): panel backing, panel shape, padding md.
struct LiveTVGlassPanelShell<Content: View>: View {
    let width: CGFloat
    let height: CGFloat
    let content: Content

    private typealias T = LiveTVGlassTokens

    init(width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content) {
        self.width = width
        self.height = height
        self.content = content()
    }

    var body: some View {
        content
            .padding(T.spacingMD)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
            .focusSection()
    }
}

/// Android LiveTvGlassPanelHeading (LiveTvGlassScreen.kt:1272-1279): labelSmall, muted, padding bottom xs.
struct LiveTVGlassPanelHeading: View {
    let text: String

    private typealias T = LiveTVGlassTokens

    var body: some View {
        Text(text)
            .font(T.labelSmall)
            .foregroundColor(T.mutedContent)
            .lineLimit(1)
            .padding(.bottom, T.spacingXS)
    }
}

// MARK: - Dropdown panel

/// Android LiveTvGlassDropdownPanel (LiveTvGlassScreen.kt:1101-1243): providers at the left with
/// "My Groups" last, the selected provider's folders (or the groups) at the right.
struct LiveTVGlassDropdownPanel: View {
    @ObservedObject var model: LiveTVGlassModel
    let size: CGSize
    /// Called after a folder or group is opened; the screen closes the panel.
    let onOpened: () -> Void
    /// (2.2 T4) A folder, group or lock menu is open over the panel (the screen disables the panel meanwhile);
    /// when it closes, focus returns to the row that opened it, else the row at its index, else the provider column.
    let menuOpen: Bool
    /// Play/Pause on a folder or group row opens its menu (Android Info, LiveTvGlassRows.kt:83-85);
    /// on a provider row, the provider menu (2.2 T6).
    let onMenu: (LiveTVGlassListMenuKind) -> Void
    /// The focused provider, folder or group row's menu, or nil; the screen's held-Select installer opens it.
    let onMenuRowFocused: (LiveTVGlassListMenuKind?) -> Void

    private enum RowField: Hashable {
        case provider(UUID)
        case myGroups
        case folder(String)
        case group(String)
    }

    private typealias T = LiveTVGlassTokens

    @State private var groupsSelected: Bool
    @State private var selectedProviderID: UUID?
    /// Decided once, when the panel opens (Android :1116-1127).
    @State private var entryField: RowField?
    @FocusState private var focusedRow: RowField?
    /// The last focused row and, for a folder or group row, its index: where focus returns after a menu.
    @State private var lastRow: RowField?
    @State private var lastRowIndex: Int?

    init(
        model: LiveTVGlassModel,
        size: CGSize,
        onOpened: @escaping () -> Void,
        menuOpen: Bool = false,
        onMenu: @escaping (LiveTVGlassListMenuKind) -> Void = { _ in },
        onMenuRowFocused: @escaping (LiveTVGlassListMenuKind?) -> Void = { _ in }
    ) {
        self.model = model
        self.size = size
        self.onOpened = onOpened
        self.menuOpen = menuOpen
        self.onMenu = onMenu
        self.onMenuRowFocused = onMenuRowFocused
        // Android :1107-1110: groups when the guide shows a group; the guide's provider, else the first.
        var groups = false
        var providerID = model.providerSections.first?.id
        switch model.selection {
        case .group?:
            groups = true
        case .folder(let sourceID, _)?:
            providerID = sourceID
        default:
            break
        }
        // Android liveTvGlassDropdownEntry (livetv-core LiveTvGlassLayout.kt), as T4's panelEntry().
        var entry: RowField?
        switch model.panelEntry() {
        case .group(let id)?:
            entry = .group(id)
        case .myGroups?:
            entry = .myGroups
        case .folder(_, let folderID)?:
            entry = .folder(folderID)
        case .provider(let id)?:
            entry = .provider(id)
        case nil:
            entry = nil
        }
        _groupsSelected = State(initialValue: groups)
        _selectedProviderID = State(initialValue: providerID)
        _entryField = State(initialValue: entry)
    }

    private var selectedSection: LiveTVGlassModel.ProviderSection? {
        model.providerSections.first(where: { $0.id == selectedProviderID })
    }

    var body: some View {
        LiveTVGlassPanelShell(width: size.width * T.panelWidthFraction, height: size.height * T.panelHeightFraction) {
            HStack(alignment: .top, spacing: T.spacingMD) {
                providerColumn
                    .frame(width: T.panelProviderColumnWidth)
                    .frame(maxHeight: .infinity, alignment: .top)
                rightColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onAppear {
            // Android :1146-1151 asks for the entry row's focus once its rows are attached.
            let target = entryField
            DispatchQueue.main.async { focusedRow = target }
        }
        .onChange(of: focusedRow) { _, row in
            guard let row else {
                onMenuRowFocused(nil)
                return
            }
            lastRow = row
            lastRowIndex = listRows.firstIndex(of: row)
            onMenuRowFocused(menuKind(for: row))
        }
        .onChange(of: menuOpen) { _, open in
            guard !open else { return }
            let target = restoredRow()
            DispatchQueue.main.async { focusedRow = target }
        }
    }

    /// The right column's rows, in order.
    private var listRows: [RowField] {
        if groupsSelected {
            return model.groups.map { .group($0.id) }
        }
        return selectedSection?.folders.map { .folder($0.id) } ?? []
    }

    private func menuKind(for row: RowField) -> LiveTVGlassListMenuKind? {
        switch row {
        case .folder(let folderID):
            guard let sourceID = selectedProviderID else { return nil }
            return .folder(sourceID: sourceID, folderID: folderID)
        case .group(let id):
            return .group(id: id)
        case .provider(let id):
            return .provider(sourceID: id)
        case .myGroups:
            return nil
        }
    }

    /// After a menu: the opener row; when a lock hid it or a delete removed it, the row now at its index
    /// (the last one past the end); else the provider column.
    private func restoredRow() -> RowField? {
        let rows = listRows
        if let row = lastRow {
            switch row {
            case .folder, .group:
                if rows.contains(row) { return row }
                if let index = lastRowIndex, !rows.isEmpty { return rows[min(index, rows.count - 1)] }
            case .provider(let id):
                if model.providerSections.contains(where: { $0.id == id }) { return row }
            case .myGroups:
                return row
            }
        }
        if groupsSelected { return .myGroups }
        if let id = selectedProviderID, model.providerSections.contains(where: { $0.id == id }) {
            return .provider(id)
        }
        return model.providerSections.first.map { .provider($0.id) } ?? .myGroups
    }

    /// Android :1162-1199.
    private var providerColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: L10n.string("livetv_glass_provider", fallback: "Provider"))
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: T.spacingXXS) {
                    ForEach(model.providerSections) { section in
                        Button {
                            groupsSelected = false
                            selectedProviderID = section.id
                        } label: {
                            LiveTVGlassPickerRowLabel(icon: LiveTVGlassPickerIcon.symbol(forName: nil), text: section.name)
                        }
                        .buttonStyle(LiveTVGlassPickerRowStyle(selected: !groupsSelected && section.id == selectedProviderID))
                        .focused($focusedRow, equals: .provider(section.id))
                        .onPlayPauseCommand { onMenu(.provider(sourceID: section.id)) }
                    }
                    Button {
                        groupsSelected = true
                    } label: {
                        LiveTVGlassPickerRowLabel(
                            icon: LiveTVGlassPickerIcon.symbol(forName: nil),
                            text: L10n.string("livetv_glass_my_groups", fallback: "My Groups")
                        )
                    }
                    .buttonStyle(LiveTVGlassPickerRowStyle(selected: groupsSelected))
                    .focused($focusedRow, equals: .myGroups)
                }
                .padding(.vertical, T.spacingXXS)
            }
            .frame(maxHeight: .infinity)
            Text(L10n.string("livetv_glass_hold_ok_options", fallback: "Hold OK or Info: options"))
                .font(T.labelSmall)
                .foregroundColor(T.mutedContent)
                .lineLimit(1)
                .padding(.top, T.spacingXS)
        }
    }

    /// Android :1200-1239: "Group" heading over the groups, else "Folder" over the provider's folders;
    /// a provider with no folders leaves the column blank.
    private var rightColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: groupsSelected
                ? L10n.string("livetv_glass_group", fallback: "Group")
                : L10n.string("livetv_glass_folder", fallback: "Folder"))
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: T.spacingXXS) {
                    if groupsSelected {
                        ForEach(model.groups) { group in
                            Button {
                                // A hold that opened the group menu may still deliver this press: ignore it.
                                guard !menuOpen else { return }
                                model.select(.group(id: group.id))
                                onOpened()
                            } label: {
                                LiveTVGlassPickerRowLabel(
                                    icon: LiveTVGlassPickerIcon.symbol(forName: group.name),
                                    text: group.name,
                                    count: group.channelCount,
                                    locked: group.isLocked
                                )
                            }
                            .buttonStyle(LiveTVGlassPickerRowStyle(selected: model.selection == .group(id: group.id)))
                            .focused($focusedRow, equals: .group(group.id))
                            .onPlayPauseCommand { onMenu(.group(id: group.id)) }
                        }
                    } else if let section = selectedSection {
                        ForEach(section.folders) { folder in
                            Button {
                                // A hold that opened the folder menu may still deliver this press: ignore it.
                                guard !menuOpen else { return }
                                model.select(.folder(sourceID: section.id, folderID: folder.id))
                                onOpened()
                            } label: {
                                LiveTVGlassPickerRowLabel(
                                    icon: LiveTVGlassPickerIcon.symbol(forName: folder.name),
                                    text: folder.name,
                                    count: folder.channelCount,
                                    locked: folder.isLocked
                                )
                            }
                            .buttonStyle(LiveTVGlassPickerRowStyle(
                                selected: model.selection == .folder(sourceID: section.id, folderID: folder.id)
                            ))
                            .focused($focusedRow, equals: .folder(folder.id))
                            .onPlayPauseCommand { onMenu(.folder(sourceID: section.id, folderID: folder.id)) }
                        }
                    }
                }
                .padding(.vertical, T.spacingXXS)
            }
        }
    }
}

// MARK: - Search panel

/// Android LiveTvGlassSearchPanel (LiveTvGlassScreen.kt:1287-1338): the field, then the matching
/// channels (LiveTvSearchResults, LiveTvScreen.kt:3240-3308); with no provider saved, the empty state.
struct LiveTVGlassSearchPanel: View {
    @ObservedObject var model: LiveTVGlassModel
    let size: CGSize
    let hasProvider: Bool
    let onAddProvider: () -> Void
    /// The screen's play action (T8); the screen closes the panel.
    let onPlay: (IPTVIndexedChannel) -> Void
    /// (2.2) The channel menu is open over the panel (the screen disables the panel meanwhile).
    var menuOpen = false
    /// Play/Pause on a result opens the channel menu for it (Android :1331-1332).
    var onMenu: (IPTVIndexedChannel) -> Void = { _ in }
    /// The focused result, or nil; the screen's held-Select installer opens the menu for it.
    var onResultFocused: (IPTVIndexedChannel?) -> Void = { _ in }
    /// 2.4 T66 (review 12, 3): the screen bumps it for each Up press or repeat it took in the panel (`moveUp`).
    var upMoves = 0

    private enum SearchField: Hashable {
        case query, addProvider
        case result(String)
    }

    private typealias T = LiveTVGlassTokens

    @State private var query = ""
    @State private var results: [IPTVIndexedChannel] = []
    @FocusState private var focusedField: SearchField?
    /// The last result that had focus; focus returns to it when the menu closes.
    @State private var lastResultID: String?

    var body: some View {
        LiveTVGlassPanelShell(width: size.width * T.panelWidthFraction, height: size.height * T.panelHeightFraction) {
            VStack(alignment: .leading, spacing: T.spacingSM) {
                if hasProvider {
                    searchContent
                } else {
                    emptyState
                }
            }
        }
        .onAppear {
            let target: SearchField = hasProvider ? .query : .addProvider
            DispatchQueue.main.async { focusedField = target }
        }
        .onChange(of: focusedField) { _, field in
            if case .result(let id)? = field {
                lastResultID = id
                onResultFocused(results.first(where: { $0.id == id }))
            } else {
                onResultFocused(nil)
            }
        }
        .onChange(of: menuOpen) { _, open in
            guard !open else { return }
            // The menu may have renamed, hidden or changed the result: search again, then refocus it.
            results = model.search(query)
            let target: SearchField
            if let id = lastResultID, results.contains(where: { $0.id == id }) {
                target = .result(id)
            } else {
                target = hasProvider ? .query : .addProvider
            }
            DispatchQueue.main.async { focusedField = target }
        }
        .testModeFocus(testFocus)
    }

    /// 2.4 T99: the focused control's name for Test Mode's state line.
    private var testFocus: TestModeFocus? {
        guard let field = focusedField else { return nil }
        switch field {
        case .query: return TestModeFocus("search.query")
        case .addProvider: return TestModeFocus("search.addProvider")
        case .result(let id):
            return results.firstIndex { $0.id == id }.map { TestModeFocus("search.result", $0 + 1) }
        }
    }

    @ViewBuilder
    private var searchContent: some View {
        // Select opens the system keyboard.
        TextField(L10n.string("livetv_search_placeholder", fallback: "Search channels and what's on"), text: $query)
            .font(T.bodyMedium)
            .focused($focusedField, equals: .query)
            .onChange(of: query) { _, newValue in
                results = model.search(newValue)
            }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if results.isEmpty {
                Text(L10n.string("livetv_search_no_results", fallback: "No channels or programmes match"))
                    .font(T.bodyMedium)
                    .foregroundColor(T.mutedContent)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: T.spacingXS) {
                            ForEach(results) { item in
                                Button {
                                    onPlay(item)
                                } label: {
                                    Text(model.displayName(item.channel))
                                        .font(T.bodyMedium)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(T.spacingSM)
                                }
                                .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
                                .focused($focusedField, equals: .result(item.id))
                                .onPlayPauseCommand { onMenu(item) }
                                .id(item.id)
                            }
                        }
                        .padding(.vertical, T.spacingXS)
                    }
                    .frame(maxHeight: .infinity)
                    .onChange(of: upMoves) { _, _ in moveUp(proxy) }
                }
            }
        }
    }

    /// 2.4 T66 (review 12, 3): Up from a result: the result above (built first, as the guide's `guideUp`), from the
    /// first the field. From the field nothing, so a held Up ends there.
    private func moveUp(_ proxy: ScrollViewProxy) {
        guard !menuOpen, case .result(let id)? = focusedField else { return }
        guard let index = results.firstIndex(where: { $0.id == id }), index > 0 else {
            focusedField = .query
            return
        }
        let previousID = results[index - 1].id
        proxy.scrollTo(previousID, anchor: nil)
        DispatchQueue.main.async { focusedField = .result(previousID) }
    }

    /// Android LiveTvEmptyState inside the search panel (:1306-1309).
    private var emptyState: some View {
        VStack(spacing: T.spacingMD) {
            Text(L10n.string("livetv_empty_state_message", fallback: "No Live TV provider saved yet"))
                .font(T.bodyMedium)
                .foregroundColor(T.content)
                .multilineTextAlignment(.center)
            Button {
                onAddProvider()
            } label: {
                Text(L10n.string("livetv_empty_state_button", fallback: "Add a provider"))
                    .font(T.titleSmall)
                    .lineLimit(1)
                    .padding(.horizontal, T.spacingLG)
                    .padding(.vertical, T.spacingSM)
            }
            .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
            .fixedSize()
            .focused($focusedField, equals: .addProvider)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Picker row

/// Android LiveTvGlassPickerRow over GlassListRow (LiveTvGlassRows.kt:43-73, GlassControls.kt:548-600):
/// leading icon 20dp, name titleSmall on one line, count bodySmall at 0.62 of the content alpha, lock icon.
private struct LiveTVGlassPickerRowLabel: View {
    let icon: String
    let text: String
    var count: Int?
    var locked = false

    private typealias T = LiveTVGlassTokens

    var body: some View {
        HStack(spacing: T.spacingMD) {
            Image(systemName: icon)
                .resizable()
                .scaledToFit()
                .frame(width: T.pickerIconSize, height: T.pickerIconSize)
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let count {
                Text("\(count)")
                    .font(T.bodySmall)
                    .lineLimit(1)
                    .opacity(0.62)
            }
            if locked {
                Image(systemName: "lock.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: T.chipIconSize, height: T.chipIconSize)
                    .opacity(0.62)
            }
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
    }
}

/// Android GlassCell with dense = true (GlassControls.kt:71-115): no focus scale; focused = selected
/// fill and the focus ring (as the guide cell, T5); selected = selected fill.
struct LiveTVGlassPickerRowStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        LiveTVGlassPickerRowBody(label: configuration.label, selected: selected)
    }
}

private struct LiveTVGlassPickerRowBody<Label: View>: View {
    let label: Label
    let selected: Bool
    @Environment(\.isFocused) private var isFocused

    private typealias T = LiveTVGlassTokens

    var body: some View {
        label
            .foregroundColor(T.content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
    }

    @ViewBuilder
    private var background: some View {
        let shape = RoundedRectangle(cornerRadius: T.cellCornerRadius, style: .continuous)
        if isFocused {
            ZStack {
                shape.fill(T.selectedFill)
                shape.strokeBorder(Color.white, lineWidth: T.focusRingWidth)
            }
        } else if selected {
            shape.fill(T.selectedFill)
        } else {
            Color.clear
        }
    }
}

// MARK: - Picker icon

/// Android liveTvGlassPickerIcon (LiveTvGlassRows.kt:103-112) over liveTvGlassFolderSportIcon
/// (livetv-core LiveTvGlassLayout.kt:279-298): a sport glyph from the folder's words, else the channel
/// icon. tvOS draws SF Symbols for Android's hand-drawn glyphs (nearest match).
enum LiveTVGlassPickerIcon {
    static let channel = "tv"

    private static let separators = CharacterSet(charactersIn: " ·-_/:|(),.")

    static func symbol(forName name: String?) -> String {
        guard let name else { return channel }
        let words = name.lowercased().components(separatedBy: separators).filter { !$0.isEmpty }
        if words.isEmpty { return channel }
        let joined = words.joined(separator: " ")
        func has(_ candidates: String...) -> Bool { candidates.contains(where: { words.contains($0) }) }
        func phrase(_ candidates: String...) -> Bool { candidates.contains(where: { joined.contains($0) }) }
        if has("nfl") || phrase("ncaa football", "college football") || has("cfb", "football") {
            return "football.fill"
        }
        if has("nba", "wnba") || phrase("ncaa basketball", "college basketball") || has("cbb", "basketball") {
            return "basketball.fill"
        }
        if has("mlb", "baseball") { return "baseball.fill" }
        if has("nhl", "hockey") { return "hockey.puck.fill" }
        if has("soccer", "futbol", "fútbol") || phrase("premier league", "la liga", "champions league") {
            return "soccerball"
        }
        if has("ufc", "mma") || has("boxing") || has("wwe", "wrestling") { return "figure.boxing" }
        if has("f1", "nascar", "racing", "motorsport") { return "flag.checkered" }
        return channel
    }
}
