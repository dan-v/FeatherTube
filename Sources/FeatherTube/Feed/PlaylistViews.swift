import SwiftUI
import TubeCore

/// A playlist's title, who made it, how many videos and how long they run, and what to do with all of it: Play All, Shuffle,
/// Continue from where you got to, Add All to Up Next. The playlist itself can't be changed from here.
/// Its height is fixed, so the rows below start where scroll anchors expect them.
struct PlaylistHeader: View {
    static let height: CGFloat = 96
    let playlist: Playlist
    let loaded: [FeedVideo]
    @Environment(AppModel.self) private var app
    @State private var busy: Action?

    private enum Action { case play, shuffle, resume, queue }

    var body: some View {
        let library = app.library, more = library.hasMore(playlist.page)
        let queued = !more && !loaded.isEmpty && loaded.allSatisfy { app.playbackLibrary.isQueued($0.id) }
        let resume = Self.continueIndex(loaded, app.playbackLibrary)
        VStack(alignment: .leading, spacing: Space.s12) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(playlist.title).tubeHeading(.pageTitle).lineLimit(1).help(playlist.title)
                Text(facts(more: more)).font(TubeStyle.meta.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(spacing: Space.s8) {
                pill("Play All", symbol: "play.fill", .play, prominent: true) { await app.playPlaylist(playlist.page) }
                pill("Shuffle", symbol: "shuffle", .shuffle) { await app.playPlaylist(playlist.page, shuffle: true) }
                if let resume {
                    let video = loaded[resume]
                    pill("Continue from #\(resume + 1)", symbol: "arrow.forward", .resume) { await app.playPlaylist(playlist.page, startingAt: video.id) }
                        .help("Play “\(video.title)” and the rest of the playlist after it")
                }
                pill(queued ? "In Up Next" : "Add All to Up Next", symbol: nil, .queue) { await app.queuePlaylist(playlist.page) }
                    .disabled(queued)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .topLeading)
    }

    /// "3Blue1Brown · 16 videos · 3 h 4 min": what's known. The running time says "at least" until every length is in.
    private func facts(more: Bool) -> String {
        let count = playlist.count ?? (more || loaded.isEmpty ? nil : loaded.count == 1 ? "1 video" : "\(loaded.count) videos")
        let total = PlaylistTotals.duration(loaded.map(\.duration), complete: !more)
        let parts = [playlist.owner, count, total].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// Where "Continue from #N" starts in these videos, from what this Mac has seen you watch.
    static func continueIndex(_ videos: [FeedVideo], _ library: PlaybackLibrary) -> Int? {
        let watched = library.watchedIDs, resumable = Set(library.resumableIDs)
        guard !watched.isEmpty || !resumable.isEmpty else { return nil }
        let state = library.state
        return PlaylistTotals.continueIndex(videos.map { video in
            guard let record = state.record(for: video.id) else { return .unwatched }
            if watched.contains(video.id) { return .watched(record.updatedAt) }
            return resumable.contains(video.id) ? .partial(record.updatedAt) : .unwatched
        })
    }

    private func pill(_ title: String, symbol: String?, _ action: Action, prominent: Bool = false, run: @escaping () async -> Void) -> some View {
        let button = Button {
            busy = action
            Task { await run(); busy = nil }
        } label: {
            HStack(spacing: Space.s6) {
                if busy == action { ProgressView().controlSize(.mini) }
                else if let symbol { Image(systemName: symbol).font(Icon.small) }
                Text(title)
            }
        }
        .disabled(busy != nil || loaded.isEmpty).fixedSize()
        return Group { if prominent { button.primaryButton() } else { button.pageButtons() } }
    }
}

/// A playlist as a card in the feed's columns: its picture with the count, and the title. Opens the playlist page.
struct PlaylistCard: View {
    let playlist: Playlist
    let width: CGFloat
    /// Under the title, who made it, where that isn't the page's own channel (search).
    var showsOwner = false
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    var body: some View {
        Button { app.navigator.openPlaylist(playlist) } label: {
            VStack(alignment: .leading, spacing: Space.cardText) {
                RemoteArtwork(url: playlist.thumbnailURL, pixels: 640, clips: false)
                    .frame(width: width, height: (width * 9 / 16).rounded())
                    // Under the picture, so an empty playlist (no picture, or one that fails to load) shows a quiet glyph
                    // instead of a grey box that looks like it's still loading. A picture that arrives covers it.
                    .background {
                        TubeStyle.placeholder.overlay {
                            Image(systemName: "list.bullet.rectangle").font(Icon.message).foregroundStyle(.tertiary)
                        }.accessibilityHidden(true)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let count = playlist.count { Chip(text: count, symbol: "list.bullet").padding(Space.chipInset) }
                    }
                    .clipShape(Radius.shape(Radius.card))
                    .hoverLift(hovering)
                VStack(alignment: .leading, spacing: Space.s4) {
                    // As a video card's text, which it sits beside in search and on a channel's Playlists tab.
                    Text(playlist.title).tubeFont(.cardTitle).lineLimit(2).multilineTextAlignment(.leading)
                    if showsOwner, let owner = playlist.owner { Text(owner).font(TubeStyle.cardMeta).foregroundStyle(.secondary).lineLimit(1) }
                }
            }.frame(width: width, alignment: .leading)
        }
        .buttonStyle(CardPressStyle()).help(playlist.title)
        .onHover { hovering = $0 }
        .accessibilityLabel([playlist.title, playlist.count, showsOwner ? playlist.owner : nil].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A channel's About panel, plain text in the reading column: the counts and joined date, the description, then its links.
struct ChannelAboutText: View {
    let page: ChannelAboutPage

    var body: some View {
        let about = page.about
        VStack(alignment: .leading, spacing: Space.s12) {
            if !about.facts.isEmpty { Text(about.facts.joined(separator: " · ")).tubeFont(.body).foregroundStyle(.secondary) }
            if !about.description.isEmpty {
                Text(page.description).tubeFont(.reading).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !about.links.isEmpty {
                VStack(alignment: .leading, spacing: Space.s4) {
                    ForEach(about.links, id: \.self) { link in
                        HStack(spacing: Space.s8) {
                            Text(link.title).font(TubeStyle.body).foregroundStyle(.secondary).lineLimit(1)
                            Link(link.display, destination: link.url).font(TubeStyle.body).lineLimit(1).help(link.url.absoluteString)
                        }
                    }
                }
                .padding(.top, Space.s6)
            }
        }
        .frame(maxWidth: WatchLayout.textWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
