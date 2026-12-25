import SwiftUI

// 2.4 T3: the glass Multiview's channel picker and tile menu (Android `MultiviewScreen.kt` at f017f4c63, `:1188-1238`
// tile menu, `:1349-1466` picker without the NFL chips, which are 2.6), and the channels the picker offers (Android
// `MultiviewFolderChannels.kt`, `MultiviewViewModel.kt:75-93`, `:216-234`, `:251-255`). The panels are hosted by
// `LiveTVGlassMultiviewViewController` as child `UIHostingController`s; its Menu press closes them (no
// `.onExitCommand` here). 2.4 T39 (G1): the picker also closes itself on `.onExitCommand` (`onClose`), as a Menu
// press SwiftUI takes never reaches the view controller; the tile menu still has none. 2.4 T57 (G1): the tile menu
// now closes itself the same way (`onClose`); the view controller fixes each Menu press's rule at key-down, so no
// handler of a press that began on a panel ends Multiview. Points = Android dp x 2.

// MARK: - Channel source

/// The picker's channels: the glass guide's model (registered by the guide) and the folder the session started from.
/// With no model (none registered, or another profile's) every list is empty.
@MainActor
final class LiveTVGlassMultiviewChannelSource {
    static let shared = LiveTVGlassMultiviewChannelSource()

    private weak var registeredModel: LiveTVGlassModel?
    private var profileID: String?
    /// Android `MultiviewFolderChannels`: the guide folder Multiview was opened from.
    private var folder: [IPTVBaseChannel] = []

    private init() {}

    /// The guide's model for `profileID`; a different profile drops the folder.
    func register(model: LiveTVGlassModel, profileID: String) {
        if self.profileID != profileID { folder = [] }
        registeredModel = model
        self.profileID = profileID
    }

    /// The guide folder shown; an empty list keeps the previous one.
    func setFolder(_ channels: [IPTVBaseChannel]) {
        guard !channels.isEmpty else { return }
        folder = channels
    }

    func clear() {
        folder = []
    }

    /// The registered model while its profile is the active one.
    var model: LiveTVGlassModel? {
        guard let registeredModel, let profileID, profileID == ProfileSettings.activeProfileID else { return nil }
        return registeredModel
    }

    /// Android `MultiviewViewModel.kt:216-234`: Favorites, then Recently Watched, then the folder when `origin` is in
    /// it; each channel once by (sourceID, rawChannelID), the first occurrence kept.
    func defaultChannels(origin: IPTVBaseChannel?) -> [IPTVBaseChannel] {
        guard let model else { return [] }
        let lists = model.multiviewPickerLists()
        var candidates = lists.favorites + lists.recent
        if let origin, folder.contains(where: { Self.sameIdentity($0, origin) }) {
            candidates += folder
        }
        var seen = Set<String>()
        return candidates.filter { seen.insert(Self.identity($0)).inserted }
    }

    /// The guide's search over every listable channel; a blank query finds nothing.
    func search(_ query: String) -> [IPTVBaseChannel] {
        guard let model, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return model.search(query).map(\.channel)
    }

    /// Android records Recently Watched when a picked channel resolves.
    func recordRecent(_ channel: IPTVBaseChannel) {
        model?.recordRecent(channelID: channel.id)
    }

    private static func identity(_ channel: IPTVBaseChannel) -> String {
        "\(channel.sourceID.uuidString)|\(channel.rawChannelID)"
    }

    private static func sameIdentity(_ lhs: IPTVBaseChannel, _ rhs: IPTVBaseChannel) -> Bool {
        lhs.sourceID == rhs.sourceID && lhs.rawChannelID == rhs.rawChannelID
    }
}

// MARK: - Picker

/// The open picker's state, owned by the view controller: the target tile, the list and the failure line.
@MainActor
final class LiveTVGlassMultiviewPickerModel: ObservableObject {
    /// The tile a pick replaces; nil adds a tile.
    let replaceTileID: Int?
    @Published private(set) var channels: [IPTVBaseChannel]
    /// Android `pickerMessage`: "Could not open …" after a failed resolve.
    @Published var message: String?
    private let defaults: [IPTVBaseChannel]

    init(replaceTileID: Int?, defaults: [IPTVBaseChannel]) {
        self.replaceTileID = replaceTileID
        self.defaults = defaults
        self.channels = defaults
    }

    /// Android `updatePickerQuery`: a blank query shows the defaults, else the search results.
    func setQuery(_ query: String) {
        let blank = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        channels = blank ? defaults : LiveTVGlassMultiviewChannelSource.shared.search(query)
    }
}

/// Android `MultiviewChannelPickerDialog` (glass, Channels chip only): the glass panel, title, search field, failure
/// line and the scrolling channel list; a row already on screen says "Added".
struct LiveTVGlassMultiviewPickerPanel: View {
    @ObservedObject var model: LiveTVGlassMultiviewPickerModel
    let showCountryPrefix: Bool
    let existingTileID: (IPTVBaseChannel) -> Int?
    let onPick: (IPTVBaseChannel) -> Void
    /// 2.4 T39 (G1): closes only the picker (the view controller records it, so the press does not end Multiview).
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    @State private var query = ""
    /// 2.4 T28 (F7): the focused row; the first row takes focus on open (Android), so a Menu press finds a focused
    /// item and reaches the view controller's `pressesBegan`, which closes the picker. 2.4 T39 (G1): a Menu press
    /// SwiftUI takes (e.g. from the search field) closes it through `.onExitCommand` → `onClose`.
    @FocusState private var focusedChannelID: IPTVBaseChannel.ID?

    var body: some View {
        GeometryReader { proxy in
            LiveTVGlassPanelShell(
                width: proxy.size.width * T.panelWidthFraction,
                height: proxy.size.height * T.panelHeightFraction
            ) {
                VStack(alignment: .leading, spacing: T.spacingSM) {
                    LiveTVGlassPanelHeading(text: model.replaceTileID == nil
                        ? L10n.string("multiview_picker_add_title", fallback: "Add a channel")
                        : L10n.string("multiview_picker_replace_title", fallback: "Replace with"))
                    TextField(
                        L10n.string("multiview_picker_search_placeholder", fallback: "Search channels"),
                        text: $query
                    )
                    .font(T.bodyMedium)
                    .onChange(of: query) { _, newQuery in
                        model.setQuery(newQuery)
                    }
                    if let message = model.message {
                        Text(message)
                            .font(T.bodySmall)
                            .foregroundColor(T.error)
                    }
                    if model.channels.isEmpty {
                        Text(L10n.string("multiview_picker_empty", fallback: "No channels match"))
                            .font(T.bodySmall)
                            .foregroundColor(T.mutedContent)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: T.spacingXS) {
                                ForEach(model.channels) { channel in
                                    row(channel)
                                }
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .onAppear {
            guard let first = model.channels.first?.id else { return }
            DispatchQueue.main.async { focusedChannelID = first }
        }
        // 2.4 T39 (G1): Menu closes only the picker, whichever of UIKit and SwiftUI takes the press.
        .onExitCommand { onClose() }
        .testModeFocus(testFocus)
    }

    /// 2.4 T99: the focused row's position for Test Mode's state line.
    private var testFocus: TestModeFocus? {
        guard let id = focusedChannelID else { return nil }
        return model.channels.firstIndex { $0.id == id }.map { TestModeFocus("picker.row", $0 + 1) }
    }

    private func row(_ channel: IPTVBaseChannel) -> some View {
        Button {
            onPick(channel)
        } label: {
            LiveTVGlassMultiviewPickerRowLabel(
                text: LiveTVGlassChannelName.display(name: channel.name, showCountryPrefix: showCountryPrefix),
                providerName: channel.sourceName,
                alreadyAdded: existingTileID(channel) != nil
            )
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedChannelID, equals: channel.id)
    }
}

/// Android `MultiviewPickerRow` (glass `GlassListRow` dense): the name, the provider at the right, "Added" when a
/// tile shows the channel.
private struct LiveTVGlassMultiviewPickerRowLabel: View {
    let text: String
    let providerName: String
    let alreadyAdded: Bool

    private typealias T = LiveTVGlassTokens

    var body: some View {
        HStack(spacing: T.spacingSM) {
            Text(text)
                .font(T.titleSmall)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !providerName.isEmpty {
                Text(providerName)
                    .font(T.bodySmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
            }
            if alreadyAdded {
                Text(L10n.string("multiview_picker_already_added", fallback: "Added"))
                    .font(T.bodySmall)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, T.spacingMD)
        .padding(.vertical, T.spacingSM)
    }
}

// MARK: - Tile menu

/// Android `MultiviewTileMenuDialog` (glass): the channel menu's panel in the centre, 720 pt wide, the tile's name as
/// the heading, rows in Android's order. Each action is the view controller's (it closes the menu first).
struct LiveTVGlassMultiviewTileMenuPanel: View {
    enum Action {
        case makeLarge, replaceChannel, addChannel, remove, shrinkToCorner, exit
    }

    let title: String
    let canAddChannel: Bool
    let onAction: (Action) -> Void
    /// 2.4 T57 (G1): closes only the menu (Menu taken by SwiftUI), like the picker's.
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    @FocusState private var focusedRow: Action?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LiveTVGlassPanelHeading(text: title)
            VStack(alignment: .leading, spacing: T.spacingSM) {
                row(L10n.string("multiview_make_large", fallback: "Make large"), .makeLarge)
                row(L10n.string("multiview_replace_channel", fallback: "Replace channel"), .replaceChannel)
                if canAddChannel {
                    row(L10n.string("multiview_add_channel", fallback: "Add channel"), .addChannel)
                } else {
                    Text(L10n.string("multiview_full", fallback: "Multiview holds up to 6 channels"))
                        .font(T.titleSmall)
                        .foregroundColor(T.mutedContent)
                        .padding(.horizontal, T.spacingMD)
                        .padding(.vertical, T.spacingSM)
                }
                row(L10n.string("multiview_remove", fallback: "Remove"), .remove, color: T.error)
                row(L10n.string("multiview_shrink_to_corner", fallback: "Shrink to corner"), .shrinkToCorner)
                row(L10n.string("multiview_exit", fallback: "Exit Multiview"), .exit, color: T.error)
            }
        }
        .padding(T.spacingMD)
        .frame(width: T.channelMenuWidth, alignment: .topLeading)
        .background(LiveTVGlassPanelFill(shape: RoundedRectangle(cornerRadius: T.panelCornerRadius, style: .continuous)))
        .focusSection()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear {
            DispatchQueue.main.async { focusedRow = .makeLarge }
        }
        // 2.4 T57 (G1): Menu closes only the menu, whichever of UIKit and SwiftUI takes the press.
        .onExitCommand { onClose() }
        .testModeFocus(testFocus)
    }

    /// 2.4 T99: the focused row's name for Test Mode's state line.
    private var testFocus: TestModeFocus? {
        guard let row = focusedRow else { return nil }
        switch row {
        case .makeLarge: return TestModeFocus("tile.menu.makeLarge")
        case .replaceChannel: return TestModeFocus("tile.menu.replaceChannel")
        case .addChannel: return TestModeFocus("tile.menu.addChannel")
        case .remove: return TestModeFocus("tile.menu.remove")
        case .shrinkToCorner: return TestModeFocus("tile.menu.shrinkToCorner")
        case .exit: return TestModeFocus("tile.menu.exit")
        }
    }

    /// The channel menu's row (`LiveTVGlassMenu.swift` `row(...)`): `color` while unfocused.
    private func row(_ text: String, _ action: Action, color: Color? = nil) -> some View {
        Button {
            onAction(action)
        } label: {
            LiveTVGlassMenuRowLabel(text: text, color: color, trailing: nil)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focusedRow, equals: action)
    }
}
