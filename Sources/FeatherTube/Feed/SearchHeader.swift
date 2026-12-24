import SwiftUI
import TubeCore

/// Search's filters at the gutter, each named by what it's set to. Searching inside a channel, the scope is a button that clears it.
struct SearchFilters: View {
    @Environment(AppModel.self) private var app
    private var library: Library { app.library }

    private static let uploadedNames: [(SearchFilter.Uploaded, String)] = [(.any, "Any time"), (.today, "Today"), (.week, "This week"), (.month, "This month"), (.year, "This year")]
    private static let lengthNames: [(SearchFilter.Length, String)] = [(.any, "Any length"), (.short, "Under 4 minutes"), (.medium, "4–20 minutes"), (.long, "Over 20 minutes")]

    var body: some View {
        let filter = library.searchFilter
        HStack(spacing: Space.s8) {
            if library.searchChannel == nil {
                pill(Self.uploadedNames, selected: filter.uploaded, help: "Uploaded") { value in
                    var filter = library.searchFilter; filter.uploaded = value; library.filterSearch(filter)
                }
                pill(Self.lengthNames, selected: filter.length, help: "Length") { value in
                    var filter = library.searchFilter; filter.length = value; library.filterSearch(filter)
                }
            }
            if let scope = library.searchChannel {
                Button { library.search(query: library.searchQuery) } label: {
                    HStack(spacing: Space.s6) {
                        Text("In \(scope.title)")
                        Image(systemName: "xmark").font(Icon.small).foregroundStyle(.secondary)
                    }
                }
                .help("Search all of YouTube instead")
            }
        }
        .pageButtons()
    }

    private func pill<Value: Hashable>(_ names: [(Value, String)], selected: Value, help: String, choose: @escaping @MainActor @Sendable (Value) -> Void) -> some View {
        Menu(names.first { $0.0 == selected }?.1 ?? "") {
            Picker(help, selection: Binding(get: { selected }, set: choose)) { ForEach(names, id: \.0) { Text($0.1).tag($0.0) } }
                .pickerStyle(.inline).labelsHidden()
        }
        .fixedSize().help(help).accessibilityLabel(help).accessibilityValue(names.first { $0.0 == selected }?.1 ?? "")
    }
}

/// The channels and playlists found beside a search's videos: channels as compact rows, then one row of playlist cards.
struct SearchExtrasRows: View {
    let found: SearchExtras
    /// The feed's columns, which the playlists take.
    let grid: GridMetrics
    @Environment(AppModel.self) private var app
    private static let channelRow: CGFloat = 36 + 2 * Space.s8

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s16) {
            if !found.channels.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(found.channels, id: \.channel.id) { result in
                        Button { app.navigator.browseChannel(result.channel) } label: {
                            HStack(spacing: Space.s12) {
                                ChannelAvatar(size: 36, url: result.channel.avatarURL)
                                VStack(alignment: .leading, spacing: Space.s2) {
                                    Text(result.channel.title).font(TubeStyle.bodyEmphasis).lineLimit(1)
                                    let detail = [result.handle, result.subscribers].compactMap { $0 }.joined(separator: " · ")
                                    if !detail.isEmpty { Text(detail).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, Space.s8).frame(height: Self.channelRow)
                        }
                        .buttonStyle(RowHover()).help("Open \(result.channel.title)")
                        // Follow (or subscribe) from the result itself, without opening the channel.
                        .overlay(alignment: .trailing) { SubscriptionControl(channel: result.channel, prominent: false).padding(.trailing, Space.s8) }
                        .frame(maxWidth: GridMetrics.listMeasure, alignment: .leading)
                        .padding(.horizontal, -Space.s8)
                    }
                }
            }
            if !found.playlists.isEmpty {
                HStack(alignment: .top, spacing: GridMetrics.spacing) {
                    ForEach(found.playlists.prefix(grid.columns)) { PlaylistCard(playlist: $0, width: grid.cardWidth, showsOwner: true) }
                }
                .frame(height: grid.rowHeight, alignment: .top)
            }
        }
    }
}
