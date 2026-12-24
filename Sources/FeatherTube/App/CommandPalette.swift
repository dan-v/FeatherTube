import AppKit
import SwiftUI
import TubeCore

/// ⌘↩, ⌘L and ⌘W reach the palette before the menus (Open Video Link…, Close) would take them, and backspace before the field, while it is open.
@MainActor
final class PaletteKeys {
    private(set) static weak var active: PaletteKeys?
    var handler: ((NSEvent) -> Bool)?
    private var monitor: Any?

    func install() {
        Self.active = self
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // The palette is in the main window: keys typed in another (the Floating Player's ⌘W, a Settings field's
            // Backspace) are that window's.
            guard let self, let window = event.window, MainWindow.isMain(window), window.attachedSheet == nil else { return event }
            return self.handle(event) ? nil : event
        }
    }

    func remove() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.active === self { Self.active = nil }
    }

    /// True when the palette used the key.
    func handle(_ event: NSEvent) -> Bool { handler?(event) ?? false }
}

/// ⌘K: one field that reaches any followed channel, any video already loaded (feeds, Watch Later,
/// search, history, queue), and the app's commands. Everything is local and in memory; typing something that matches nothing
/// offers a YouTube search for it (a pasted video, playlist or channel link opens). A first character scopes it
/// (`PaletteScope`): `>` commands, `@` channels, `?` a YouTube search. What it lists is `PaletteContents`' to say.
struct CommandPalette: View {
    let contents: PaletteContents
    let playVideo: (FeedVideo) -> Void
    /// False when the queue is full.
    let queueVideo: (FeedVideo) -> Bool
    let openInFloatingPlayer: (FeedVideo) -> Void
    /// Whether it's saved now.
    let toggleWatchLater: (FeedVideo) -> Bool
    let isInWatchLater: (String) -> Bool
    let isQueued: (String) -> Bool
    let copyLink: (URL) -> Void
    let openChannel: (Channel) -> Void
    let openLink: (String) -> Void
    let search: (String) -> Void
    let used: (PaletteRecents) -> Void
    let close: () -> Void
    /// The shortcuts are open over it: the field still has the keys, but nothing they say is for the row underneath.
    var isCovered: () -> Bool = { false }
    @State private var query = ""
    @State private var scope: PaletteScope?
    @State private var selectedID: String?
    /// What the last action did, said in the footer for a moment: "Link copied".
    @State private var confirmation: Confirmation?
    @State private var finder = PaletteFinder()
    @State private var keys = PaletteKeys()
    @FocusState private var focused: Bool

    private struct Confirmation: Equatable {
        let text: String
        let id = UUID()
    }

    private static let width: CGFloat = 580

    // MARK: Acting

    private func run(_ item: PaletteItem) {
        var remembered = contents.used
        switch item.kind {
        case .channel(let channel): remembered.used(channel: channel.id)
        case .command: remembered.used(command: item.id)
        default: break
        }
        if remembered != contents.used { used(remembered) }
        close()
        switch item.kind {
        case .video(let video): playVideo(video)
        case .channel(let channel): openChannel(channel)
        case .command(let action): action()
        case .link(let link): openLink(link)
        case .search(let text): search(text)
        }
    }

    private enum Action { case open, floating, queue, copyLink, watchLater }

    private var selectedItem: PaletteItem? {
        let items = finder.results(in: contents, for: query, scope: scope)
        return selectedID.flatMap { id in items.first { $0.id == id } } ?? items.first
    }

    /// The actions that apply to what's selected, in the footer's order.
    private func actions(for item: PaletteItem?) -> [Action] {
        guard let item else { return [] }
        var list: [Action] = [.open]
        if item.video != nil { list += [.floating, .queue] }
        if item.link != nil { list.append(.copyLink) }
        if item.video != nil { list.append(.watchLater) }
        return list
    }

    @discardableResult
    private func perform(_ action: Action) -> Bool {
        // The results can change after the field was focused or its submit action was registered.
        guard !isCovered(), let item = selectedItem, actions(for: item).contains(action) else { return false }
        switch action {
        case .open: run(item)
        case .floating:
            guard let video = item.video else { return false }
            close(); openInFloatingPlayer(video)
        case .queue:
            guard let video = item.video else { return false }
            if isQueued(video.id) { confirm("Already in Up Next") }
            else { confirm(queueVideo(video) ? "Added to Up Next" : "Up Next is full") }
        case .copyLink:
            guard let link = item.link else { return false }
            copyLink(link); confirm("Link copied")
        case .watchLater:
            guard let video = item.video else { return false }
            confirm(toggleWatchLater(video) ? "Saved to Watch Later" : "Removed from Watch Later")
        }
        return true
    }

    private func confirm(_ text: String) {
        let shown = Confirmation(text: text)
        withAnimation(Motion.fast) { confirmation = shown }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if confirmation == shown { withAnimation(Motion.fade) { confirmation = nil } } }
    }

    /// ⌘↩, ⌘L and ⌘W, ahead of the menus. ⌘L never reaches the search field behind the palette, nor ⌘W the window: with no video
    /// to save, it closes the palette.
    func handleKey(_ event: NSEvent) -> Bool {
        guard !isCovered() else { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        // Backspace in an empty field takes the scope's chip off. The field editor would swallow it before `onKeyPress`.
        if event.keyCode == 51, flags.isEmpty, query.isEmpty, scope != nil {
            withAnimation(Motion.fast) { scope = nil }
            return true
        }
        let isReturn = event.keyCode == GridKey.Code.returnKey || event.keyCode == GridKey.Code.enter
        let letter = flags == .command ? event.charactersIgnoringModifiers?.lowercased() : nil
        // Held down: taken, so neither the field nor a menu hears it, but done once.
        if event.isARepeat, isReturn || event.keyCode == GridKey.Code.escape || letter == "l" || letter == "w" { return true }
        guard flags == .command else { return false }
        if isReturn { return perform(.floating) || perform(.open) }
        switch letter {
        case "l": perform(.copyLink); return true
        case "w": if !perform(.watchLater) { close() }; return true
        default: return false
        }
    }

    private func moveSelection(by offset: Int, in items: [PaletteItem]) -> KeyPress.Result {
        guard !items.isEmpty else { return .ignored }
        let index = selectedID.flatMap { id in items.firstIndex { $0.id == id } }
        let next = index.map { $0 + offset } ?? (selectedID == nil ? offset : 0)
        let item = items[min(items.count - 1, max(0, next))]
        selectedID = item.id
        // Focus stays in the field, so VoiceOver hears nothing of the move unless told: the row, as it's labelled.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: item.spoken,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
        return .handled
    }

    /// A prefix typed first becomes the scope's chip; the field keeps the rest.
    private func takeScope(from text: String) {
        guard scope == nil else { return }
        let parsed = PaletteScope.parse(text)
        guard let found = parsed.scope else { return }
        scope = found; query = parsed.query
    }

    // MARK: Layout

    private static let rowHeight: CGFloat = 32, headerHeight: CGFloat = 24, listCap: CGFloat = 380

    /// A heading above the first item of each section; a lone item (a link, a search) gets none.
    private func heading(at index: Int, in items: [PaletteItem]) -> String? {
        guard let section = items[index].section else { return nil }
        return index == 0 || items[index - 1].section != section ? section : nil
    }

    /// The highlight is a neutral fill; the text on it stays as it was.
    private func row(_ item: PaletteItem, highlighted: Bool) -> some View {
        Button { run(item) } label: {
            HStack(spacing: Space.s8) {
                Image(systemName: item.symbol).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(item.title).lineLimit(1).layoutPriority(1)
                Spacer(minLength: Space.s8)
                Text(item.detail).font(TubeStyle.meta).lineLimit(1).foregroundStyle(.secondary)
                if let keys = item.keys { KeyCaps(keys).fixedSize() }
            }
            .font(TubeStyle.body)
            .foregroundStyle(.primary)
            .padding(.horizontal, Space.s12).frame(height: Self.rowHeight)
        }
        .buttonStyle(RowHover(selected: highlighted)).id(item.id)
        .accessibilityLabel(item.spoken)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }

    private func hint(_ keys: String, _ action: String, spoken: String) -> some View {
        HStack(spacing: Space.s6) {
            Text(keys).font(TubeStyle.badge).padding(.horizontal, 5).padding(.vertical, 2)
                .background(Fill.selected, in: Radius.shape(Radius.chip))
            Text(action).font(TubeStyle.meta).lineLimit(1)
        }
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore).accessibilityLabel("\(spoken): \(action)")
    }

    @ViewBuilder
    private func hint(for action: Action, item: PaletteItem) -> some View {
        switch action {
        case .open: hint("↩", item.video != nil ? "Play" : "Open", spoken: "Return")
        case .floating: hint("⌘↩", "Floating Player", spoken: "Command Return")
        case .queue: hint("⌥↩", "Up Next", spoken: "Option Return")
        case .copyLink: hint("⌘L", "Copy Link", spoken: "Command L")
        case .watchLater: hint("⌘W", item.video.map { isInWatchLater($0.id) } == true ? "Remove from Watch Later" : "Watch Later", spoken: "Command W")
        }
    }

    private var scopeChip: some View {
        HStack(spacing: Space.s4) {
            Text(scope?.rawValue ?? "").font(TubeStyle.metaEmphasis.monospaced()).foregroundStyle(.secondary)
            Text(scope?.name ?? "").font(TubeStyle.metaEmphasis)
        }
        .padding(.horizontal, Space.s8).frame(height: 22)
        .background(Fill.selected, in: Radius.shape(Radius.control))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Searching \(scope?.name ?? "")")
        .accessibilityHint("Delete with an empty field to search everything")
    }

    private var placeholder: String {
        switch scope {
        case .commands: "Find a command"
        case .channels: "Find a channel"
        case .youtube: "Search YouTube"
        case nil: "Find a video, channel or command"
        }
    }

    private var emptyMessage: String {
        switch scope {
        case .commands: "No matching commands"
        case .channels: "No matching channels"
        case .youtube: "Type what to search for"
        case nil: "Nothing matches"
        }
    }

    var body: some View {
        let items = finder.find(in: contents, for: query, scope: scope)
        let highlighted = selectedID.flatMap { id in items.first { $0.id == id } } ?? items.first
        let listHeight = items.isEmpty ? 44 : min(Self.listCap, CGFloat(items.count) * Self.rowHeight
            + CGFloat(items.indices.count { heading(at: $0, in: items) != nil }) * (Self.headerHeight + 2) + 16)
        VStack(spacing: 0) {
            HStack(spacing: Space.s12) {
                Image(systemName: "magnifyingglass").font(Icon.regular).foregroundStyle(.secondary).accessibilityHidden(true)
                if scope != nil { scopeChip.transition(.opacity) }
                TextField(placeholder, text: $query)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                    .accessibilityLabel(scope.map { "Search \($0.name)" } ?? "Search everything")
                    .onSubmit { perform(.open) }
                    .submitScope()
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.option) { return perform(.queue) ? .handled : .ignored }
                        return perform(.open) ? .handled : .ignored
                    }
            }.padding(.horizontal, Space.s16).frame(height: 52)
            Divider()
            list(items, highlightedID: highlighted?.id).frame(height: listHeight, alignment: .top)
            Divider()
            // Escape closing a palette needs no label; these teach something. Only what applies to the selection is shown.
            HStack(spacing: Space.s16) {
                if let highlighted {
                    ForEach(Array(actions(for: highlighted).enumerated()), id: \.offset) { _, action in hint(for: action, item: highlighted) }
                }
                Spacer(minLength: 0)
                if let confirmation {
                    Text(confirmation.text).font(TubeStyle.metaEmphasis).foregroundStyle(.primary).lineLimit(1)
                        .transition(.opacity).id(confirmation.id)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(.horizontal, Space.s16).frame(height: 32)
        }
        .frame(width: Self.width)
        // Over a grid of thumbnails the glass alone lets pictures through behind the text (in light mode most); a backing
        // of the window's colour keeps the rows readable while the glass still shows what's beneath.
        .background(ModalPanel.backing, in: Radius.shape(Radius.panel))
        .floatingSurface(in: Radius.shape(Radius.panel))
        .elevation(.modal, in: Radius.shape(Radius.panel))
        .onAppear {
            focused = true
            keys.install()
        }
        .onDisappear { keys.remove() }
        .background { KeyHandlerUpdater(keys: keys, handler: handleKey) }
        .onChange(of: query) { _, text in selectedID = nil; takeScope(from: text) }
        .onChange(of: scope) { _, _ in selectedID = nil }
        .onChange(of: confirmation) { _, shown in
            if let shown { NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: shown.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue]) }
        }
        .onKeyPress(.downArrow) { moveSelection(by: 1, in: finder.results(in: contents, for: query, scope: scope)) }
        .onKeyPress(.upArrow) { moveSelection(by: -1, in: finder.results(in: contents, for: query, scope: scope)) }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func list(_ items: [PaletteItem], highlightedID: String?) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    if items.isEmpty {
                        Text(emptyMessage).font(TubeStyle.body).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading).padding(.horizontal, Space.s12)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if let section = heading(at: index, in: items) {
                            Text(section).font(TubeStyle.metaEmphasis).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: Self.headerHeight, maxHeight: Self.headerHeight, alignment: .bottomLeading)
                                .padding(.horizontal, Space.s12).padding(.bottom, Space.s2)
                                .accessibilityAddTraits(.isHeader)
                        }
                        row(item, highlighted: item.id == highlightedID)
                    }
                }.padding(Space.s8)
            }
            .onChange(of: selectedID) { _, id in
                if let id, items.contains(where: { $0.id == id }) { reader.scrollTo(id) }
            }
            .onChange(of: items.map(\.id)) { _, ids in
                if let selectedID, ids.contains(selectedID) { reader.scrollTo(selectedID) }
            }
        }
    }
}

/// Hands the key monitor the current view's handler on every update, so it acts on what's shown now.
private struct KeyHandlerUpdater: View {
    let keys: PaletteKeys
    let handler: (NSEvent) -> Bool
    var body: some View {
        keys.handler = handler
        return Color.clear.accessibilityHidden(true)
    }
}
