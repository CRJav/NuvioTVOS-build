import SwiftUI

/// A provider as the Sports settings list it.
struct SportsSettingsProvider: Identifiable, Equatable {
    /// As in `SportsSettings.providerOrder`.
    let id: String
    let name: String
    /// One that is turned off keeps its place.
    let isOn: Bool
}

/// The Sports settings. Each change is stored at once, and the store tells the open page. Later rows go into the sections
/// below, in Android's order: those of the cards after "Choose Channel on Click", "Leagues" as a section at the end.
struct SportsSettingsWindow: View {
    let data: SportsData
    /// In the order of the provider list.
    let providers: [SportsSettingsProvider]
    let onClose: () -> Void

    private typealias T = LiveTVGlassTokens

    private enum Field: Hashable {
        case done, spoilers, chooseChannel, up(String), down(String), city
    }

    @State private var city = ""
    @FocusState private var focus: Field?

    private var store: SportsSettingsStore? { SportsSettingsStore(profileID: data.profileID) }

    private var ordered: [SportsSettingsProvider] {
        data.settings.providerOrder(for: providers.map(\.id)).compactMap { id in providers.first { $0.id == id } }
    }

    var body: some View {
        SportsWindowFrame(width: 1300, height: 920, onClose: onClose) {
            VStack(alignment: .leading, spacing: T.spacingMD) {
                heading
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: T.spacingLG) {
                            sportsSection
                            providerSection(proxy)
                            citySection
                        }
                        // Room for the larger highlighted button at the edge.
                        .padding(T.spacingSM)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // On Done, not on the first row: a second OK must not reveal the scores.
        .defaultFocusIfAvailable($focus, .done)
        .onAppear {
            city = data.settings.homeCity
            DispatchQueue.main.async { focus = .done }
        }
        // Not with every letter: each change starts a new search for the live card's channel.
        .onChange(of: focus) { old, _ in
            if old == .city { saveCity() }
        }
        .onDisappear { saveCity() }
    }

    /// Done stays in sight at the top; nothing to scroll to.
    private var heading: some View {
        HStack(spacing: T.spacingLG) {
            Text(SportsWords.settings)
                .font(.system(size: 40, weight: .bold))
                .foregroundColor(T.content)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Text(SportsWords.done)
                    .font(T.titleSmall)
            }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
            .focused($focus, equals: .done)
        }
        .frame(maxWidth: .infinity)
        .focusSection()
    }

    // MARK: - Sections

    private var sportsSection: some View {
        section(SportsWords.sports) {
            toggle(
                SportsWords.showScoreSpoilers, SportsWords.showScoreSpoilersHint,
                isOn: data.settings.showsScoreSpoilers, .spoilers
            ) { store?.setShowsScoreSpoilers($0) }
            toggle(
                SportsWords.chooseChannelOnClick, SportsWords.chooseChannelOnClickHint,
                isOn: data.settings.choosesChannelOnClick, .chooseChannel
            ) { store?.setChoosesChannelOnClick($0) }
        }
    }

    private func providerSection(_ proxy: ScrollViewProxy) -> some View {
        let ordered = ordered
        return section(SportsWords.providerOrder) {
            hint(ordered.isEmpty ? SportsWords.noProviders : SportsWords.providerOrderHint)
            ForEach(ordered) { provider in
                providerRow(
                    provider, isFirst: provider.id == ordered.first?.id, isLast: provider.id == ordered.last?.id, proxy
                )
                .id(provider.id)
            }
        }
    }

    private var citySection: some View {
        section(SportsWords.homeCity) {
            hint(SportsWords.homeCityHint)
            TextField(SportsWords.homeCityField, text: $city)
                .font(T.bodyMedium)
                .autocorrectionDisabled()
                .focused($focus, equals: .city)
                .onSubmit { saveCity() }
                .accessibilityLabel(SportsWords.homeCity)
        }
    }

    private func section<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: T.spacingXS) {
            LiveTVGlassPanelHeading(text: title)
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    // MARK: - Rows

    private func toggle(
        _ title: String, _ detail: String, isOn: Bool, _ field: Field, set: @escaping (Bool) -> Void
    ) -> some View {
        Button { set(!isOn) } label: {
            HStack(spacing: T.spacingLG) {
                VStack(alignment: .leading, spacing: T.spacingXXS) {
                    Text(title)
                        .font(T.titleSmall)
                        .lineLimit(1)
                    Text(detail)
                        .font(T.labelSmall)
                        .foregroundColor(T.mutedContent)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(isOn ? SportsWords.on : SportsWords.off)
                    .font(T.titleSmall)
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, T.spacingMD)
            .padding(.vertical, T.spacingSM)
        }
        .buttonStyle(LiveTVGlassPickerRowStyle(selected: false))
        .focused($focus, equals: field)
    }

    private func providerRow(
        _ provider: SportsSettingsProvider, isFirst: Bool, isLast: Bool, _ proxy: ScrollViewProxy
    ) -> some View {
        HStack(spacing: T.spacingSM) {
            Text(provider.name)
                .font(T.titleSmall)
                .foregroundColor(T.content)
                .lineLimit(1)
            if !provider.isOn {
                Text(SportsWords.off)
                    .font(T.labelSmall)
                    .foregroundColor(T.mutedContent)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: T.spacingLG)
            // Alone it has nowhere to go.
            if !(isFirst && isLast) {
                moveButton(SportsWords.moveUp, "arrow.up", provider, by: -1, isAtEnd: isFirst, .up(provider.id), proxy)
                moveButton(SportsWords.moveDown, "arrow.down", provider, by: 1, isAtEnd: isLast, .down(provider.id), proxy)
            }
        }
        .padding(.leading, T.spacingMD)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func moveButton(
        _ title: String, _ icon: String, _ provider: SportsSettingsProvider, by step: Int, isAtEnd: Bool, _ field: Field,
        _ proxy: ScrollViewProxy
    ) -> some View {
        Button { move(provider, by: step, field, proxy) } label: { LiveTVGlassPillLabel(icon: icon, text: title) }
            .buttonStyle(LiveTVGlassPillButtonStyle(selected: false, standalone: true))
            // Dimmed, neither hidden nor disabled: the highlight stays on it at the end (C0014).
            .opacity(isAtEnd ? 0.5 : 1)
            .focused($focus, equals: field)
            .accessibilityLabel(title + ", " + provider.name)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(T.labelSmall)
            .foregroundColor(T.mutedContent)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Changes

    private func move(_ provider: SportsSettingsProvider, by step: Int, _ field: Field, _ proxy: ScrollViewProxy) {
        guard let order = data.settings.providerOrder(for: providers.map(\.id), moving: provider.id, by: step) else { return }
        store?.setProviderOrder(order)
        // The highlight goes with the provider.
        DispatchQueue.main.async {
            focus = field
            proxy.scrollTo(provider.id)
        }
    }

    private func saveCity() {
        store?.setHomeCity(city)
    }
}
