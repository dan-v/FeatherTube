import AppKit
import SwiftUI
import TubeCore

/// One menu described once and drawn two ways: as SwiftUI menu content (••• menus, context menus) and as an `NSMenu` (the grid's
/// right click, which AppKit opens).
enum MenuEntry {
    case divider
    case button(String, enabled: Bool = true, key: KeyEquivalent? = nil, shift: Bool = false, action: () -> Void)
    /// A checkmarked item; choosing it calls `action`, which decides what changes.
    case check(String, on: Bool, enabled: Bool = true, action: () -> Void)
    case submenu(String, [MenuEntry])
    /// The system's Share menu (Messages, Mail, AirDrop, Notes, Reminders…) for a link, with its title as the subject.
    case share(URL, title: String)
}

struct MenuEntries: View {
    let entries: [MenuEntry]
    /// Shows key letters beside their items (see `VideoActions.showsKeys`).
    var showsKeys = false

    var body: some View {
        ForEach(entries.indices, id: \.self) { index in
            switch entries[index] {
            case .divider: Divider()
            case let .button(title, enabled, key, shift, action):
                if showsKeys, let key {
                    Button(title, action: action).disabled(!enabled).keyboardShortcut(key, modifiers: shift ? .shift : [])
                } else {
                    Button(title, action: action).disabled(!enabled)
                }
            case let .check(title, on, enabled, action):
                Toggle(title, isOn: Binding(get: { on }, set: { _ in action() })).disabled(!enabled)
            case let .submenu(title, children):
                // Through AnyView: a view whose body holds its own type can't name that type.
                Menu(title) { AnyView(MenuEntries(entries: children)) }
            case let .share(url, title):
                ShareLink(item: url, subject: Text(title)) { Text("Share") }
            }
        }
    }

    @MainActor
    static func menu(_ entries: [MenuEntry], showsKeys: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .divider:
                menu.addItem(.separator())
            case let .button(title, enabled, key, shift, action):
                let item = ActionItem(title: title, handler: action)
                item.isEnabled = enabled
                // Only the grid builds this menu. It belongs to no menu bar, so the letter works only while it's open.
                if showsKeys, let key {
                    item.keyEquivalent = shift ? String(key.character).uppercased() : String(key.character)
                    item.keyEquivalentModifierMask = []
                }
                menu.addItem(item)
            case let .check(title, on, enabled, action):
                let item = ActionItem(title: title, handler: action)
                item.isEnabled = enabled
                item.state = on ? .on : .off
                menu.addItem(item)
            case let .submenu(title, children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = Self.menu(children)
                menu.addItem(item)
            case let .share(url, title):
                _ = title   // AppKit's picker takes the link alone
                menu.addItem(NSSharingServicePicker(items: [url]).standardShareMenuItem)
            }
        }
        return menu
    }

    private final class ActionItem: NSMenuItem {
        private let handler: () -> Void

        init(title: String, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(invoke), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError("init(coder:) is not used") }
        @objc private func invoke() { handler() }
    }
}

/// The speed a channel's videos play at, wherever a channel has a menu: a card's, the sidebar's, the channel page's, Settings'.
@MainActor
enum ChannelSpeedMenu {
    /// The player's whole list is longer than a menu wants.
    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    static func entries(for channelID: String, playback: PlayerModel) -> [MenuEntry] {
        let rate = playback.channelRate(for: channelID)
        return [.check("Usual Speed", on: rate == nil) { playback.setChannelRate(nil, for: channelID) }, .divider]
            + speeds.map { speed in .check(SpeedMenu.label(speed), on: rate == speed) { playback.setChannelRate(speed, for: channelID) } }
    }
}
