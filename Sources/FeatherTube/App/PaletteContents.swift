import Foundation
import TubeCore

/// One row of the palette, and what choosing it does.
struct PaletteItem: Identifiable {
    enum Kind {
        case video(FeedVideo), channel(Channel)
        case command(() -> Void), link(String), search(String)
    }
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let kind: Kind
    /// The heading it's listed under; a link or a search stands alone.
    let section: String?
    /// A command's shortcut, as key caps.
    var keys: String? = nil

    /// The row for VoiceOver, which doesn't hear the heading it's under.
    var spoken: String { [title, detail.isEmpty ? section : detail, keys].compactMap { $0 }.joined(separator: ", ") }

    /// The video it's about, for the video actions.
    var video: FeedVideo? {
        switch kind {
        case .video(let video): video
        default: nil
        }
    }

    /// What ⌘L copies.
    var link: URL? {
        switch kind {
        case .video(let video): video.url
        case .channel(let channel): channel.url
        case .command, .link, .search: nil
        }
    }
}

struct PaletteCommand {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    /// Its shortcut, drawn as key caps at the row's end (`ShortcutCatalog` has them, so the palette and the `?` sheet agree).
    let keys: String?
    let action: () -> Void

    init(_ title: String, _ symbol: String, _ action: @escaping () -> Void, id: String? = nil, detail: String = "", keys: String? = nil) {
        self.id = id ?? "cmd:" + title
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.keys = keys
        self.action = action
    }
}

/// The loaded videos, prepared for ranking once and again only when they change, not on every keystroke.
struct PaletteVideoIndex {
    private let loaded: [FeedVideo], played: [String]
    /// Once each, in the order they were loaded, and how each is ranked.
    let videos: [FeedVideo], candidates: [PaletteCandidate]

    init(_ contents: PaletteContents) {
        loaded = contents.videos; played = Self.played(contents)
        var seen = Set<String>()
        videos = loaded.filter { seen.insert($0.id).inserted }
        let recency = Dictionary(played.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        candidates = videos.map { video in
            PaletteCandidate(fields: [.init(video.title, scattered: false), .init(video.channelTitle, adjust: -20, scattered: false)],
                             recency: recency[video.id])
        }
    }
    func isOf(_ contents: PaletteContents) -> Bool { loaded == contents.videos && played == Self.played(contents) }
    private static func played(_ contents: PaletteContents) -> [String] { contents.recents.prefix(6).map(\.id) }
}

/// Everything the palette can reach, and what it lists of it for what's typed.
struct PaletteContents {
    var channels: [Channel] = []
    var videos: [FeedVideo] = []
    /// Shown before the commands when nothing is typed: what you played last, newest first.
    var recents: [FeedVideo] = []
    /// Commands and channels used from the palette before, newest first.
    var used = PaletteRecents()
    var recentSearches: [String] = []
    var commands: [PaletteCommand] = []

    /// Ranked results gathered under their headings, each heading where its best match ranked, so the best match still leads. What has
    /// no heading (a link, a search) stands alone, where it ranked. This is the order the arrows move in.
    func results(for query: String, scope: PaletteScope?, videos: PaletteVideoIndex) -> [PaletteItem] {
        var groups: [[PaletteItem]] = [], places: [String: Int] = [:]
        for item in ranked(query, scope, videos) {
            if let place = item.section.flatMap({ places[$0] }) { groups[place].append(item); continue }
            if let section = item.section { places[section] = groups.count }
            groups.append([item])
        }
        return groups.flatMap { $0 }
    }

    private func commandItem(_ command: PaletteCommand, section: String) -> PaletteItem {
        PaletteItem(id: command.id, title: command.title, detail: command.detail, symbol: command.symbol, kind: .command(command.action), section: section, keys: command.keys)
    }
    private func channelItem(_ channel: Channel, section: String = "Channels") -> PaletteItem {
        PaletteItem(id: "ch:" + channel.id, title: channel.title, detail: "", symbol: "person.crop.circle", kind: .channel(channel), section: section)
    }
    private func videoItem(_ video: FeedVideo, section: String = "Videos", recent: Bool = false) -> PaletteItem {
        PaletteItem(id: (recent ? "recent:" : "v:") + video.id, title: video.title, detail: video.channelTitle,
                    symbol: recent ? "clock.arrow.circlepath" : "play.rectangle", kind: .video(video), section: section)
    }
    private func searchItem(_ text: String) -> PaletteItem {
        PaletteItem(id: "search", title: "Search YouTube for “\(text)”", detail: "", symbol: "magnifyingglass", kind: .search(text), section: nil)
    }

    /// Recently used commands, newest first, as far as they're still offered.
    private var recentCommands: [PaletteCommand] {
        let byID = Dictionary(commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return used.commands.compactMap { byID[$0] }
    }

    /// Channels opened from here, then the channels of what you played last.
    private var recentChannels: [Channel] {
        let followed = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>(), list: [Channel] = []
        for id in used.channels {
            guard let channel = followed[id] ?? recents.first(where: { $0.channelID == id }).map(Self.creator), seen.insert(id).inserted else { continue }
            list.append(channel)
        }
        for video in recents.prefix(20) where !video.channelID.isEmpty && seen.insert(video.channelID).inserted {
            list.append(followed[video.channelID] ?? Self.creator(of: video))
        }
        return list
    }

    private static func creator(of video: FeedVideo) -> Channel { Channel(id: video.channelID, title: video.channelTitle, avatarURL: video.avatarURL) }

    /// Nothing typed: what you used last, in sections, then the first commands.
    private var recentItems: [PaletteItem] {
        let videos = recents.prefix(5).map { videoItem($0, section: "Recent", recent: true) }
        let channels = recentChannels.prefix(4).map { channelItem($0, section: "Recent Channels") }
        let last = recentCommands.prefix(4), lastIDs = Set(last.map(\.id))
        return videos + channels + last.map { commandItem($0, section: "Recent Commands") }
            + commands.filter { !lastIDs.contains($0.id) }.prefix(8).map { commandItem($0, section: "Commands") }
    }

    private func ranked(_ query: String, _ scope: PaletteScope?, _ videos: PaletteVideoIndex) -> [PaletteItem] {
        let terms = query.trimmingCharacters(in: .whitespaces)
        let match = PaletteMatch.Query(terms)
        switch scope {
        case .commands:
            let recent = recentCommands, recentIDs = Set(recent.map(\.id))
            if terms.isEmpty { return recent.map { commandItem($0, section: "Recent Commands") } + commands.filter { !recentIDs.contains($0.id) }.map { commandItem($0, section: "Commands") } }
            return rank(commands.map { (commandItem($0, section: "Commands"), PaletteCandidate(fields: [.init($0.title)], recency: used.rank(command: $0.id))) }, match)
        case .channels:
            let recent = recentChannels.filter { channel in channels.contains { $0.id == channel.id } }, recentIDs = Set(recent.map(\.id))
            if terms.isEmpty { return recent.map { channelItem($0, section: "Recent Channels") } + channels.filter { !recentIDs.contains($0.id) }.map { channelItem($0) } }
            return following(terms, match)
        case .youtube:
            let earlier = recentSearches.filter { terms.isEmpty || PaletteMatch.score(terms, in: $0) != nil && $0 != terms }.prefix(8).map { text in
                PaletteItem(id: "recent-search:" + text, title: text, detail: "", symbol: "clock.arrow.circlepath", kind: .search(text), section: "Recent Searches")
            }
            return (terms.isEmpty ? [] : [searchItem(terms)]) + earlier
        case nil:
            guard !terms.isEmpty else { return recentItems }
            return everything(terms, match, videos)
        }
    }

    /// `@`: the channels you follow by that name, then the channel whose handle it is and a search, so a name you don't follow
    /// leads somewhere too. Names that only hold its letters come after the handle.
    private func following(_ terms: String, _ match: PaletteMatch.Query) -> [PaletteItem] {
        func named(scattered: Bool) -> [PaletteItem] {
            rank(channels.map { (channelItem($0), PaletteCandidate(fields: [.init($0.title, scattered: scattered)], recency: used.rank(channel: $0.id))) }, match)
        }
        let followed = named(scattered: false), ids = Set(followed.map(\.id))
        let handle = VideoLink.handleLink(terms).map { [linkItem("Open @" + terms.trimmingPrefix("@"), "person.crop.circle", $0)] } ?? []
        return followed + handle + named(scattered: true).filter { !ids.contains($0.id) } + [searchItem(terms)]
    }

    private func rank(_ pairs: [(PaletteItem, PaletteCandidate)], _ match: PaletteMatch.Query, limit: Int = 30) -> [PaletteItem] {
        PaletteRanking.rank(match, pairs.map(\.1), limit: limit).map { pairs[$0.index].0 }
    }

    /// Unscoped: everything ranked together, with a YouTube search last.
    private func everything(_ terms: String, _ match: PaletteMatch.Query, _ videos: PaletteVideoIndex) -> [PaletteItem] {
        // The same rule as the search field: a pasted link has one place to go, and a channel's handle is what gets searched for.
        let searchTerms: String
        switch VideoLink.searchInput(terms) {
        case .video: return [linkItem("Open Video", "play.rectangle", terms)]
        case .playlist: return [linkItem("Open Playlist", "list.bullet", terms)]
        case .channel: return [linkItem("Open Channel", "person.crop.circle", terms)]
        case .shorts: return [linkItem("Shorts aren’t supported", "nosign", terms)]
        case .search(let query):
            // Only YouTube knows which channel a handle is, so it can also be searched for.
            if Navigator.channelLink(terms) != nil { return [linkItem("Open Channel", "person.crop.circle", terms), searchItem(query)] }
            searchTerms = query
        }
        // Each list is ranked on its own, then merged by score; ties keep this order: commands, channels, videos.
        var scored: [(score: Int, order: Int, item: PaletteItem)] = []
        func add(_ item: PaletteItem, _ score: Int) { scored.append((score, scored.count, item)) }
        for command in commands {
            let item = commandItem(command, section: "Commands")
            let candidate = PaletteCandidate(fields: [.init(command.title, wordStarts: true)], bias: 10, recency: used.rank(command: command.id))
            if let score = PaletteRanking.score(match, candidate) { add(item, score) }
        }
        for channel in channels {
            if let score = PaletteRanking.score(match, PaletteCandidate(fields: [.init(channel.title)], bias: 5, recency: used.rank(channel: channel.id))) { add(channelItem(channel), score) }
        }
        for hit in PaletteRanking.rank(match, videos.candidates, limit: 30) { add(videoItem(videos.videos[hit.index]), hit.score) }
        let ranked = scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }.prefix(30).map(\.item)
        return ranked + [searchItem(searchTerms)]
    }

    private func linkItem(_ title: String, _ symbol: String, _ link: String) -> PaletteItem {
        PaletteItem(id: "link", title: title, detail: link, symbol: symbol, kind: .link(link), section: nil)
    }
}

/// The results on screen, found once each time the palette is drawn: its keys act on those. One that comes after more was typed and
/// before that's drawn finds its own, so Return never opens what the shorter text found.
@MainActor final class PaletteFinder {
    private var index: PaletteVideoIndex?
    private var shown: (query: String, scope: PaletteScope?, items: [PaletteItem])?

    func find(in contents: PaletteContents, for query: String, scope: PaletteScope?) -> [PaletteItem] {
        if index?.isOf(contents) != true { index = PaletteVideoIndex(contents) }
        let items = contents.results(for: query, scope: scope, videos: index!)
        shown = (query, scope, items)
        return items
    }

    func results(in contents: PaletteContents, for query: String, scope: PaletteScope?) -> [PaletteItem] {
        if let shown, shown.query == query, shown.scope == scope { return shown.items }
        return find(in: contents, for: query, scope: scope)
    }
}
