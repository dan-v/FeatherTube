import SwiftUI
import TubeCore

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    /// The feeds, then what you've kept.
    private static let feeds: [Route] = [.latest, .home]
    private static let library: [Route] = [.watchLater, .history]

    @State private var channelsHeaderHovered = false

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("Sidebar")
        #endif
        SelectableList {
            Section { ForEach(Self.feeds, id: \.self, content: pageRow) }
            Section("Library") { ForEach(Self.library, id: \.self, content: pageRow) }
            channelSections
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder private var channelSections: some View {
        // A few channels, not all of them: those with the newest uploads in Latest, newest first (`Library.recentChannels`,
        // kept as Latest loads), then All Channels for the rest. Quiet: no counts, no dots, nothing to clear. ⌘K finds any
        // channel by name. With no subscriptions, no empty Channels header.
        if !app.library.channels.isEmpty { channelList }
    }

    private var channelList: some View {
        Section {
            ForEach(app.library.recentChannels) { row($0) }
            SidebarPageLabel(title: "All Channels", symbol: Route.channels.symbol).tag(Route.channels)
        } header: {
            HStack {
                Text("Channels")
                Spacer()
                // Shown with the header under the pointer, at the rows' trailing inset.
                Button { app.managingSubscriptions = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(QuietButtonStyle(font: Icon.small))
                    .revealed(channelsHeaderHovered)
                    .help("Manage subscriptions (⇧⌘M)").accessibilityLabel("Manage subscriptions")
            }
            .contentShape(Rectangle())
            .onHover { inside in withAnimation(Motion.fast) { channelsHeaderHovered = inside } }
        }
    }

    @ViewBuilder private func pageRow(_ page: Route) -> some View {
        let label = SidebarPageLabel(title: page.name ?? "", symbol: page.symbol)
        // A video dropped on Watch Later is saved there.
        if page == .watchLater { label.videoDropTarget { app.saveToWatchLater($0) }.tag(page) }
        else { label.tag(page) }
    }

    private func row(_ channel: Channel) -> some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("SidebarChannelRow")
        #endif
        return Label {
            Text(channel.title).lineLimit(1)
        } icon: {
            // 16 in the page rows' 20 pt box: icon-sized, as the symbols are, so the label starts at the same gap. A 20 pt
            // avatar filled its box and crowded the name.
            ChannelAvatar(size: 16, url: channel.avatarURL).frame(width: 20, height: 20)
        }
        // Dragged out of the app as the channel’s link. Made when the drag starts.
        .itemProvider { DragPayload.itemProvider(for: channel) }
        // A view of its own, built when the menu opens: inline, every row built its items while drawing (120 rows at launch).
        .tag(Route.channel(channel.id)).help(channel.title).contextMenu {
            ChannelRowMenu(channel: channel)
        }
    }
}

/// The sidebar's list and its selection. Apart from `SidebarView`, so a page switch, which changes what the selection reads,
/// redraws this and the rows whose selection changed, not the sidebar's body with every channel row in it.
private struct SelectableList<Content: View>: View {
    @Environment(AppModel.self) private var app
    @ViewBuilder let content: Content

    /// A row is a page, a channel's included.
    private var selection: Binding<Route?> {
        // While watching, no feed is "current": choosing any row returns to browsing it.
        Binding(get: { app.sidebarSelectionCleared ? nil : app.library.selection },
                set: { if let route = $0 { app.navigator.selectPage(route) } })
    }

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("SidebarList")
        #endif
        List(selection: selection) { content }
    }
}

/// A page row: its symbol in the accent and its title. The system styles the selected row (semibold on macOS 27, WWDC26 289),
/// so page rows and channel rows select alike, as Finder's and Mail's do.
struct SidebarPageLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        Label { Text(title).lineLimit(1) } icon: { SidebarSymbol(name: symbol) }
    }
}

/// In the accent, as Finder's and Mail's are: grey in an inactive window, and white, as the title is, on the chosen row while that's
/// filled with the accent (the sidebar has the keyboard). A view of its own because only what's inside the icon is told of the fill.
private struct SidebarSymbol: View {
    let name: String
    @Environment(\.appearsActive) private var active
    @Environment(\.backgroundProminence) private var background

    private var style: AnyShapeStyle {
        if background == .increased { return AnyShapeStyle(.primary) }
        return active ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary)
    }

    var body: some View {
        // Outlines throughout: the sidebar fills some symbols on its own (Home, Latest) and not others. 13 pt, so the widest
        // (Home) still fits the box: at 15 several overflowed it and sat off-centre against the label.
        Image(systemName: name).symbolVariant(.none).font(.system(size: 13))
            .foregroundStyle(style)
            // A 20 pt box, as tall as a channel's avatar, so page and channel rows share one rhythm.
            .frame(width: 20, height: 20)
    }
}
