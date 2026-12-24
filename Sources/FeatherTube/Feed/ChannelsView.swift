import SwiftUI
import TubeCore

/// Every channel you follow, alphabetical, as a grid of names with their pictures: the sidebar lists only the few with the
/// newest uploads, and its All Channels row opens this. Nothing here counts or marks anything. The toolbar's field narrows
/// it as you type, as History's does. A click opens the channel; the right click is the sidebar rows' menu.
/// The arrows go from name to name as they do between cards.
struct ChannelsView: View {
    @Environment(AppModel.self) private var app
    static let cellHeight: CGFloat = 36 + 2 * Space.s8
    private static let narrowest: CGFloat = 220

    @State private var list = ListPlace.Handle()
    private var page: PageMemory { app.navigator.memory(of: Route.channels.pageKey) }

    /// What's typed in the toolbar's field, read only here.
    private var query: String { app.navigator.searchText.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        let library = app.library, query = query
        // Kept alphabetical by the library; a filter keeps that order.
        let shown = library.channels(named: query)
        VStack(alignment: .leading, spacing: Space.s16) {
            header(library)
            if shown.isEmpty {
                Group {
                    if library.channels.isEmpty {
                        PageMessage(symbol: "person.2", title: "No subscriptions yet", detail: "Add a channel, or sync from YouTube.") {
                            Button("Manage Subscriptions…") { app.managingSubscriptions = true }
                                .pageButtons()
                        }
                    } else {
                        PageMessage(symbol: "magnifyingglass", title: "No matching channels", detail: "Nothing you follow has “\(query)” in its name. Press Return to search YouTube for it.")
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .onAppear { page.returnToTop() }   // other words make another list
            } else {
                ScrollViewReader { reader in
                ScrollView {
                    Color.clear.frame(height: 0).id("channels-top")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.narrowest), spacing: Space.gridColumn, alignment: .leading)],
                              alignment: .leading, spacing: Space.s4) {
                        ForEach(shown) { ChannelCell(channel: $0) }
                    }
                    .background(ListPlace(page: page, handle: list))
                    .padding(.horizontal, Space.s8).padding(.bottom, Space.s32)
                }
                .scrollContentBackground(.hidden)
                .padding(.horizontal, -Space.s8)
                // Chosen again in the sidebar, or with its key: back to the top, as the feeds do.
                .onChange(of: app.navigator.topRequest) { _, _ in withAnimation(Motion.scroll) { reader.scrollTo("channels-top", anchor: .top) } }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, TubeStyle.gutter)
        .padding(.top, GridMetrics.topInset)
        .background(GridKeys(handle: handleKey))
        .onAppear { app.ringed = nil }   // the last page's
        .onChange(of: app.gridEntryRequest) { _, _ in page.ring = nil; move(.down) }
    }

    /// The names as they lie on the page, and the part of it in view.
    private func layout(of shown: [Channel]) -> (names: TubeCore.GridLayout, view: ClosedRange<CGFloat>) {
        let metrics = GridMetrics(width: list.view?.bounds.width ?? 0, minimumCard: Self.narrowest)
        return (TubeCore.GridLayout(metrics: .init(columns: metrics.columns, cell: CGSize(width: metrics.cardWidth, height: Self.cellHeight),
                                          columnGap: Space.gridColumn, rowGap: Space.s4), sectionCounts: [shown.count]),
                list.view?.sight.rows ?? 0...0)
    }

    /// False where there are no names to move between.
    @discardableResult
    private func move(_ direction: GridKey.Direction) -> Bool {
        let shown = app.library.channels(named: query), (names, view) = layout(of: shown)
        guard let next = names.move(direction, from: shown.firstIndex { $0.id == page.ring?.card }, in: view) else { return false }
        page.ring = .init(card: shown[next].id, index: next)
        app.ringed = shown[next].id
        if let offset = names.offset(revealing: next, in: view) { list.view?.scroll(by: offset - view.lowerBound) }
        return true
    }

    /// The ringed channel, while it's in sight.
    private var chosen: Channel? {
        let shown = app.library.channels(named: query), (names, view) = layout(of: shown)
        return shown.firstIndex { $0.id == app.ringed }.flatMap { names.shows($0, in: view) ? shown[$0] : nil }
    }

    /// The feeds' keys that apply here: the arrows (or H J K L), Return, O or C to open, Y copies the link; Space and the like for the
    /// next screen; / search, ? the shortcuts, U Up Next.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard !app.showingShortcuts, !app.showingPalette, !app.expandedPlayer else { return false }
        if let turn = PageTurn(event) { list.view?.enclosingScrollView?.turn(turn); return true }
        switch GridKey.action(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, shift: event.modifierFlags.contains(.shift),
                              commandLike: !event.modifierFlags.isDisjoint(with: [.command, .control, .option])) {
        case .move(let direction): return move(direction)
        case .play, .openChannel:
            guard let chosen else { return false }
            app.navigator.browseChannel(chosen)
        case .copyLink:
            guard let chosen else { return false }
            app.copy(chosen.url)
        case .clearSelection: return app.clearNoticeOrRing()
        case .toggleUpNext: app.showingQueue.toggle()
        case .search: app.focusSearch()
        case .shortcuts: app.showingShortcuts = true
        default: return false
        }
        return true
    }

    /// Whose list this is on the left, managing it on the right: one 28 pt bar at the page's top.
    private func header(_ library: Library) -> some View {
        HStack(spacing: Space.s8) {
            Text("Your YouTube subscriptions")
                .font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: Space.s12)
            Button("Manage Subscriptions…") { app.managingSubscriptions = true }
                .pageButtons().help("Manage subscriptions (⇧⌘M)")
        }
        .frame(minHeight: TubeStyle.controlHeight)
    }
}

/// One channel: its picture and name. Its own view, so a hover redraws one cell.
private struct ChannelCell: View {
    let channel: Channel
    @Environment(AppModel.self) private var app
    var body: some View {
        Button { app.navigator.browseChannel(channel) } label: {
            HStack(spacing: Space.s12) {
                ChannelAvatar(size: 36, url: channel.avatarURL)
                Text(channel.title).font(TubeStyle.cardTitle).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(Space.s8)
            .frame(height: ChannelsView.cellHeight)
        }
        .buttonStyle(RowHover())
        .overlay {
            if app.ringed == channel.id {
                Radius.shape(Radius.control).strokeBorder(Color.accentColor, lineWidth: 2.5)
            }
        }
        .help(channel.title)
        // Dragged out as the channel's link, as from the sidebar.
        .onDrag { DragPayload.itemProvider(for: channel) }
        .contextMenu { ChannelRowMenu(channel: channel) }
        .accessibilityLabel(channel.title)
        .accessibilityHint("Opens the channel")
    }
}

/// A channel's right-click menu, in the sidebar and on the Channels page.
struct ChannelRowMenu: View {
    let channel: Channel
    @Environment(AppModel.self) private var app
    var body: some View {
        Menu("Playback Speed") { MenuEntries(entries: ChannelSpeedMenu.entries(for: channel.id, playback: app.playback)) }
        Button("Search This Channel") { app.navigator.browseChannel(channel); app.searchFocusRequest &+= 1 }
    }
}
