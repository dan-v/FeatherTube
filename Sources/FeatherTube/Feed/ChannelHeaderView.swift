import SwiftUI
import TubeCore

/// The top of a channel's page: its banner, edge to edge from the window's top and fading into the page, then the avatar, the name and
/// counts with what you can do beside them, and under those the tabs and, on Videos, the order. Without a banner (or before the first
/// load brings the header) it starts at the avatar.
struct ChannelHeaderView: View {
    let channel: Channel
    let header: ChannelHeader?
    /// The content width between the gutters; the banner runs past it to the page's edges.
    let width: CGFloat
    let freshness: String?
    @Binding var tab: ChannelTab
    @Binding var sort: ChannelSort
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var displayScale

    /// Below this what you can do goes under the name.
    private static let compactWidth: CGFloat = 640
    private static let avatarSize: CGFloat = 88
    /// Of the banner below the toolbar; a wide window crops it rather than giving it the page.
    private static let bannerLimit: CGFloat = 220
    /// How far the avatar rises into the banner's fade.
    private nonisolated static let overlap: CGFloat = 36
    /// Eased at both ends, so no line shows where it starts or stops.
    private static let fade = [(0.0, 0.0), (0.25, 0.1), (0.5, 0.5), (0.75, 0.9), (1, 1)].map { Gradient.Stop(color: TubeStyle.canvas.opacity($0.1), location: $0.0) }
    private var compact: Bool { width < Self.compactWidth }

    var body: some View {
        #if DEBUG || DEV_HARNESS
        let _ = DevHarness.drew("ChannelHeader")
        #endif
        VStack(alignment: .leading, spacing: Space.s16) {
            if let header, let aspect = header.bannerAspect, width > 0 {
                banner(header, aspect: aspect).padding(.bottom, -Self.overlap - Space.s16)
            }
            identity
            tabRow
        }
    }

    /// Up under the toolbar, whose glass floats on it. The fade is a gradient of the page's own colour over the picture: nothing to
    /// blur or mask as it scrolls.
    private func banner(_ header: ChannelHeader, aspect: Double) -> some View {
        let bar = app.detailFrame.minY, page = width + 2 * TubeStyle.gutter
        let height = min((page / aspect).rounded(), Self.bannerLimit) + bar
        let source = header.banner(forPixels: Int(max(page, height * aspect) * displayScale))
        // As wide as it's offered, never a width of its own: a fixed one is a minimum, and the window couldn't be made narrower.
        return RemoteArtwork(url: source?.url, pixels: source?.width ?? 1060)
            .frame(maxWidth: .infinity).frame(height: height)
            .overlay(alignment: .bottom) {
                LinearGradient(stops: Self.fade, startPoint: .top, endPoint: .bottom).frame(height: 96)
            }
            .onGeometryChange(for: Bool.self, of: { $0.frame(in: .named("feed-scroll")).maxY > bar + Self.overlap }) { showing in
                app.bannerShown = showing ? channel.id : nil
            }
            .onDisappear { if app.bannerShown == channel.id { app.bannerShown = nil } }
            .padding(.horizontal, -TubeStyle.gutter)
            .padding(.top, 1 - GridMetrics.topInset - bar)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var identity: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s12)) : AnyLayout(HStackLayout(alignment: .bottom, spacing: Space.s16))
        return layout {
            HStack(alignment: .bottom, spacing: Space.s16) {
                ChannelAvatar(size: Self.avatarSize, url: header?.avatar ?? channel.avatarURL, pixels: 240)
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(channel.title).tubeHeading(.display).lineLimit(1).help(channel.title)
                    if let facts { Text(facts).tubeFont(.body).foregroundStyle(.secondary).lineLimit(1) }
                }
                .padding(.bottom, Space.s4)
            }
            if !compact { Spacer(minLength: 0) }
            HStack(spacing: Space.s8) {
                SubscriptionControl(channel: channel)
                if Channel.isValidID(channel.id) { ChannelSpeedMenuButton(channel: channel) }
            }
            .padding(.bottom, compact ? 0 : Space.s6)
        }
    }

    /// "@handle · 8.76M subscribers · 247 videos", and how fresh the page is when that's worth saying.
    private var facts: String? {
        let parts = [header?.handle, header?.subscribers, header?.videos, freshness].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var tabRow: some View {
        HStack(spacing: Space.s16) {
            Picker("Channel tab", selection: $tab) {
                Text("Videos").tag(ChannelTab.videos); Text("Live").tag(ChannelTab.live)
                Text("Playlists").tag(ChannelTab.playlists); Text("About").tag(ChannelTab.about)
            }
            .pickerStyle(.tabs).labelsHidden().fixedSize()
            Spacer(minLength: 0)
            // Hidden rather than gone on the other tabs, so the tabs don't move.
            Menu(sort.title) {
                Picker("Sort videos", selection: $sort) { ForEach(ChannelSort.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
            .pageButtons().fixedSize()
            .help("Sort videos").accessibilityLabel("Sort videos").accessibilityValue(sort.title)
            .opacity(tab == .videos ? 1 : 0).disabled(tab != .videos).accessibilityHidden(tab != .videos)
        }
    }
}

/// The speed this channel's videos play at, beside its Subscribe button and named by it once one is set.
private struct ChannelSpeedMenuButton: View {
    let channel: Channel
    @Environment(AppModel.self) private var app

    var body: some View {
        let rate = app.playback.channelRate(for: channel.id)
        Menu {
            MenuEntries(entries: ChannelSpeedMenu.entries(for: channel.id, playback: app.playback))
        } label: {
            Text(rate.map(SpeedMenu.label) ?? "Speed")
        }
        .pageButtons().fixedSize()
        .help("The speed this channel’s videos play at")
        .accessibilityLabel("Playback speed for \(channel.title)").accessibilityValue(rate.map(SpeedMenu.label) ?? "Usual speed")
    }
}
