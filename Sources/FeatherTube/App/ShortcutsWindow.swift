import AppKit
import SwiftUI
import TubeCore

/// `?` (or ⌘/, Help ▸ Keyboard Shortcuts): every shortcut on one glass panel over the window, the palette's surface and
/// entrance. Drawn from `ShortcutCatalog`, the table the palette's key caps come from too. Escape, `?` or a click outside closes it.
struct ShortcutSheetLayer: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                if app.showingShortcuts {
                    ModalPanel.scrim.ignoresSafeArea().onTapGesture { app.showingShortcuts = false }.transition(.opacity)
                    // Within the window whatever its height: the list scrolls rather than running off the bottom.
                    ShortcutSheet(close: { app.showingShortcuts = false }, height: proxy.size.height - ModalPanel.top - Space.s24)
                        .padding(.top, ModalPanel.top).padding(.horizontal, Space.s24).transition(Motion.notice)
                        .accessibilityAddTraits(.isModal)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .animation(Motion.snappy, value: app.showingShortcuts)
        // Opened over ⌘K, closing it leaves the keys with ⌘K's field: handed to the grid, typing there would run its keys.
        .onChange(of: app.showingShortcuts) { _, showing in if !showing && !app.showingPalette { app.returnKeysFromPalette() } }
    }
}

private struct ShortcutSheet: View {
    let close: () -> Void
    /// The room it has, top to bottom.
    let height: CGFloat
    @State private var monitor: Any?
    @State private var place = PageMemory()
    @State private var list = ListPlace.Handle()

    /// Two columns: what you do while browsing on the left, the player on the right.
    private var columns: [[ShortcutCatalog.Group]] {
        let groups = ShortcutCatalog.groups
        let right = Set(["Player", "Floating Player"])
        return [groups.filter { !right.contains($0.title) }, groups.filter { right.contains($0.title) }]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s8) {
                Image(systemName: "keyboard").font(Icon.regular).foregroundStyle(.secondary)
                Text("Keyboard shortcuts").tubeHeading(.sectionTitle)
                Spacer(minLength: Space.s16)
                KeyCap("esc")
                Text("to close").font(TubeStyle.meta).foregroundStyle(.secondary)
            }
            .padding(.horizontal, Space.s16).frame(height: 48)
            TubeStyle.line.frame(height: 1)
            ScrollView {
                HStack(alignment: .top, spacing: Space.s32) {
                    ForEach(columns.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: Space.s16) {
                            ForEach(columns[index], id: \.title) { group($0) }
                        }
                        .frame(width: 330, alignment: .topLeading)
                    }
                }
                .padding(Space.s16)
                .background(ListPlace(page: place, handle: list))
            }
            // The header (48), its line and the footer (36 and a line) take the rest.
            .frame(maxHeight: max(120, min(620, height - 86)))
            TubeStyle.line.frame(height: 1)
            Text("Single keys work while the videos have the keys, not while you type. Media keys and Control Center control playback too.")
                .font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(2)
                .padding(.horizontal, Space.s16).frame(height: 36, alignment: .leading)
        }
        .frame(width: 2 * 330 + Space.s32 + 2 * Space.s16)
        .fixedSize(horizontal: false, vertical: true)
        // Glass alone let bright thumbnails show through the text (seen on screen): a near-opaque base under it, as the palette has.
        .background(ModalPanel.backing, in: Radius.shape(Radius.panel))
        .floatingSurface(in: Radius.shape(Radius.panel))
        .elevation(.modal, in: Radius.shape(Radius.panel))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard shortcuts")
        .accessibilityAction(.escape, close)
        // Only while it's open: Escape or ? closes it, and what scrolls a page scrolls the list, wherever the keys are (the grid, the
        // video, nowhere).
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard MainWindow.isMain(event.window) else { return event }   // Settings and the Floating Player keep theirs
                let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
                if plain ? event.keyCode == GridKey.Code.escape || event.charactersIgnoringModifiers == "?"
                    : event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "." {
                    if !event.isARepeat { close() }   // the ? that opened it can still be held
                    return nil
                }
                if let turn = PageTurn(event) ?? PageTurn(arrow: event) { list.view?.enclosingScrollView?.turn(turn); return nil }
                return event
            }
        }
        .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    }

    private func group(_ group: ShortcutCatalog.Group) -> some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            Text(group.title).font(TubeStyle.metaEmphasis).foregroundStyle(.secondary)
            ForEach(group.entries, id: \.id) { entry in
                HStack(alignment: .firstTextBaseline, spacing: Space.s12) {
                    KeyCaps(entry.keys).frame(width: 132, alignment: .trailing)
                    Text(entry.title).font(TubeStyle.body).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A shortcut as key caps: each key in its own `badge` chip on `Fill.selected`, the palette footer's look. Words such as
/// "or" and "over it" stay plain text between them.
struct KeyCaps: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    /// "Q  or  ⌘U" → caps Q, ⌘U and the word "or": parts are split on double spaces. "Hold ⌥ over it" is the
    /// cap ⌥ with the words around it.
    static func parts(_ keys: String) -> [(text: String, isKey: Bool)] {
        keys.components(separatedBy: "  ").filter { !$0.isEmpty }.flatMap { part -> [(text: String, isKey: Bool)] in
            if part == "or" || part == "/" { return [(part, false)] }
            guard part.hasSuffix(" over it") else { return [(part, true)] }
            return [("Hold", false), (String(part.dropLast(" over it".count).dropFirst("Hold ".count)), true), ("over it", false)]
        }
    }

    var body: some View {
        HStack(spacing: Space.s4) {
            ForEach(Array(Self.parts(keys).enumerated()), id: \.offset) { _, part in
                if part.isKey { KeyCap(part.text) } else { Text(part.text).font(TubeStyle.meta).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement().accessibilityLabel(keys)
    }
}

/// One key cap: `badge` on `Fill.selected` at `Radius.chip`.
struct KeyCap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(TubeStyle.badge).foregroundStyle(.primary).lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(Fill.selected, in: Radius.shape(Radius.chip))
    }
}
