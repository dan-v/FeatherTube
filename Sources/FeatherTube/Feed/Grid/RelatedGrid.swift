import SwiftUI
import TubeCore

/// More to watch: the feed's grid on the watch page, as cards under the details or, in the side column, pictures beside their words.
/// The arrow keys and the flight into the player belong to the feed, so it has neither.
struct RelatedGrid: View {
    let videos: [FeedVideo]
    let shape: GridShape
    var columns = 1
    @Environment(AppModel.self) private var app

    var body: some View {
        let library = app.playbackLibrary
        let _ = (library.watchedIDs, library.progress, library.queuedIDs, app.library.channel(forID: ""))
        let content = Self.content(videos, shape: shape, columns: columns, app: app)
        Host(content: content, app: app)
            .frame(maxWidth: .infinity).frame(height: GridView.layout(content).height)
    }

    static func content(_ videos: [FeedVideo], shape: GridShape, columns: Int, app: AppModel) -> GridContent {
        GridContent(sections: [.init(title: "", videos: videos)], card: { [weak app] video in
            app.map { GridCard(video, app: $0, avatar: shape.kind == .card, split: shape.kind == .beside) } ?? GridCard(video: video, words: CardWords(title: video.title))
        }, shape: shape, columns: columns)
    }

    private struct Host: NSViewRepresentable {
        let content: GridContent, app: AppModel
        func makeNSView(context: Context) -> GridView { GridView(app: app, keys: false) }
        func updateNSView(_ view: GridView, context: Context) { view.show(content) }
        static func dismantleNSView(_ view: GridView, coordinator: ()) { view.end() }
    }
}

extension GridCard {
    /// A video as this app knows it now: how far you are, whether it's queued, its channel's picture.
    @MainActor init(_ video: FeedVideo, app: AppModel, watched: Date? = nil, showsDate: Bool = true, showsChannel: Bool = true, showsViews: Bool = true,
                    avatar: Bool = true, split: Bool = false) {
        let status = CardStatus(video.id, library: app.playbackLibrary)
        let date = RelativeDateLabel.text(for: video, watched: watched, published: showsDate), views = showsViews ? video.views : nil
        self.init(video: video,
                  // On a channel's own page, which names no channel, recency leads.
                  words: CardWords(title: video.title, channel: showsChannel ? video.channelTitle : nil,
                                   facts: (showsChannel ? [views, date] : [date, views]).compactMap { $0 },
                                   queued: status.queued, members: video.membersOnly == true, avatar: showsChannel && avatar, split: split),
                  avatar: app.library.channel(forID: video.channelID)?.avatarURL ?? video.avatarURL, status: status)
    }
}
