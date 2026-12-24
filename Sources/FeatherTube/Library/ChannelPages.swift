import Foundation
import Observation
import TubeCore

/// What a channel's page shows beside its newest videos (which are a `Page` of the library's): the Live, Playlists and About tabs, and
/// its videos in another order. Read when first shown and kept while the channel is among those visited last. All public: signing in or
/// out changes none of it.
@MainActor @Observable
final class ChannelPages {
    /// One tab's answer per channel, with what's loading and what failed.
    struct Tab<Value> {
        fileprivate(set) var values: [String: Value] = [:]
        fileprivate(set) var loading: Set<String> = []
        fileprivate(set) var errors: [String: String] = [:]
        /// On its way, or about to be asked for.
        func isAwaited(_ channelID: String) -> Bool { loading.contains(channelID) || values[channelID] == nil }
    }
    private(set) var playlists = Tab<[Playlist]>()
    private(set) var about = Tab<ChannelAboutPage>()

    /// The channel whose page shows a tab other than Videos, and the one whose videos are in another order: what a refresh reads again.
    @ObservationIgnored var shownTab: (channel: String, tab: ChannelTab)?
    @ObservationIgnored var shownSort: (channel: String, sort: ChannelSort)?

    /// Set by the app (PublicChannel), absent in checks.
    @ObservationIgnored var fetchStreams: ((Channel) async throws -> [FeedVideo])?
    @ObservationIgnored var fetchPlaylists: ((Channel) async throws -> [Playlist])?
    @ObservationIgnored var fetchAbout: ((Channel) async throws -> ChannelAboutPage)?
    @ObservationIgnored var fetchSortedUploads: ((Channel, ChannelSort) async throws -> FeedPage)?
    @ObservationIgnored private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) { self.now = now }

    /// The lists of videos, by channel and which it is. Not observed itself: a view observes the page it reads.
    @ObservationIgnored private var lists: [String: Page] = [:]
    private func list(_ key: String) -> Page {
        if let known = lists[key] { return known }
        let created = Page()
        lists[key] = created
        return created
    }
    /// The Live tab: streams on now and past.
    func streams(of channelID: String) -> Page { list(channelID + "/live") }
    /// The Videos tab in an order other than Latest: its first page, then more as you scroll.
    func uploads(of channelID: String, by sort: ChannelSort) -> Page { list(channelID + "/" + sort.rawValue) }

    func load(_ tab: ChannelTab, of channel: Channel, force: Bool = false) {
        switch tab {
        case .videos: break
        case .live:
            // What's live now changes within a session: read again once stale, like the Videos tab, not kept from the morning.
            let list = streams(of: channel.id)
            guard let fetchStreams, force || Page.isStale(list.read, now: now()) else { return }
            load(list) { FeedPage(videos: try await fetchStreams(channel), more: nil) }
        case .playlists: load(\.playlists, channel, force: force, using: fetchPlaylists)
        case .about: load(\.about, channel, force: force, using: fetchAbout)
        }
    }

    func load(_ sort: ChannelSort, of channel: Channel, force: Bool = false) {
        let list = uploads(of: channel.id, by: sort)
        guard sort != .latest, let fetchSortedUploads, force || list.read == nil else { return }
        load(list) { try await fetchSortedUploads(channel, sort) }
    }

    /// Reads again the tab or order on screen. False when that's the channel's newest videos, which are the library's to read.
    func refreshShown(_ channel: Channel) -> Bool {
        if let shownTab, shownTab.channel == channel.id { load(shownTab.tab, of: channel, force: true); return true }
        if let shownSort, shownSort.channel == channel.id { load(shownSort.sort, of: channel, force: true); return true }
        return false
    }

    /// Playlists' or About's failure, read and put away.
    func dismissError(_ tab: ChannelTab, of channelID: String) {
        if tab == .playlists { playlists.errors[channelID] = nil } else { about.errors[channelID] = nil }
    }

    func forget(_ channelID: String) {
        playlists.values[channelID] = nil; about.values[channelID] = nil
        playlists.errors[channelID] = nil; about.errors[channelID] = nil
        for key in lists.keys where key.hasPrefix(channelID + "/") { lists[key] = nil }
    }

    /// Anything on its way, for the harness.
    var loading: Bool { !playlists.loading.isEmpty || !about.loading.isEmpty || lists.values.contains(where: \.refreshing) }

    private func load<Value>(_ tab: ReferenceWritableKeyPath<ChannelPages, Tab<Value>>, _ channel: Channel, force: Bool,
                             using fetch: ((Channel) async throws -> Value)?) {
        guard let fetch, force || self[keyPath: tab].values[channel.id] == nil, !self[keyPath: tab].loading.contains(channel.id) else { return }
        self[keyPath: tab].loading.insert(channel.id); self[keyPath: tab].errors[channel.id] = nil
        Task { [weak self] in
            do {
                let value = try await fetch(channel)
                self?[keyPath: tab].values[channel.id] = value
            } catch {
                self?[keyPath: tab].errors[channel.id] = Self.failure(error)
            }
            self?[keyPath: tab].loading.remove(channel.id)
        }
    }

    private func load(_ list: Page, _ fetch: @escaping () async throws -> FeedPage) {
        guard !list.refreshing else { return }
        list.refreshing = true; list.error = nil
        Task {
            do { list.replace(with: try await fetch(), read: now()) }
            catch { list.error = AppFailure(message: Self.failure(error)) }
            list.refreshing = false
        }
    }

    private static func failure(_ error: any Error) -> String {
        FailureMessage.isConnectionFailure(error) ? FailureMessage.unreachable : error.localizedDescription
    }
}
