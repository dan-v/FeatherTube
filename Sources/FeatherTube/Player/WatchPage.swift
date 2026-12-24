import AVFoundation
import AppKit
import SwiftUI
import TubeCore

enum WatchLayout {
    /// Keeps the title and channel row on screen under the video at any window height.
    private static let reservedBelowPlayer: CGFloat = 140
    /// Between the toolbar and the picture.
    static let stageTop: CGFloat = 12
    /// The inline picture's corners; the hero lands on the same radius, so nothing snaps when it hands over.
    static let cornerRadius: CGFloat = Radius.panel
    /// Text past this measure is hard to read, however wide the picture above it.
    static let textWidth: CGFloat = 720
    /// A tall picture leaves black bars rather than a column too narrow for the details under it.
    private static let narrowestColumn: CGFloat = 640
    /// Between the reading column and the one beside it.
    static let sideGap: CGFloat = Space.s32
    /// The side column's widths: a 160 pt picture and two lines of title beside it, growing with the window.
    static let sideWidths: ClosedRange<CGFloat> = 340...440
    /// Narrower than this, the essentials, description and comments are better with the whole width than beside a column.
    static let narrowestReading: CGFloat = 560
    /// The side column's width under a picture `width` wide (Up next and More to watch, beside the details, under the
    /// picture's right edge), or nil when the details are one column, as on a narrow window. Two columns from 932 pt: the
    /// reading column keeps at least 560 and the side column at least 340. Wider, the side column is 30 % of the width, up
    /// to 440, and the reading column takes the rest, so nothing but the gap sits between them.
    static func sideColumn(width: CGFloat) -> CGFloat? {
        let side = min(sideWidths.upperBound, max(sideWidths.lowerBound, (width * 0.3).rounded()))
        return width - side - sideGap >= narrowestReading ? side : nil
    }
    /// The side column's pictures.
    static let sidePicture: CGFloat = 160
    static let scrollSpace = "watch-scroll"

    /// The stage on a page of this size: the picture itself where it can be, inset by the gutter. Only a picture
    /// narrower than 1.3:1 (or the minimum height) leaves black bars inside it.
    static func stageSize(width: CGFloat, height: CGFloat, aspect: CGFloat) -> CGSize {
        let room = max(0, width - 2 * TubeStyle.gutter)
        let stageHeight = max(230, min(height - stageTop - reservedBelowPlayer, room / max(1.3, aspect)))
        let pictureWidth = stageHeight * aspect
        return CGSize(width: min(room, aspect < 1.3 ? max(narrowestColumn, pictureWidth) : pictureWidth), height: stageHeight)
    }
    /// The stage in window points, for a page whose top left and size are `page`'s.
    static func stageFrame(in page: CGRect, aspect: CGFloat) -> CGRect {
        let size = stageSize(width: page.width, height: page.height, aspect: aspect)
        return CGRect(x: page.midX - size.width / 2, y: page.minY + stageTop, width: size.width, height: size.height)
    }
    static func fit(aspect: CGFloat, in rect: CGRect) -> CGRect { FullscreenStageView.fit(aspect: aspect, in: rect) }
}

/// One scrolling page: the video inset from the edges, then under it its details at the picture's width, with what's queued
/// and more to watch in a column beside them when there's room (below them when there isn't).
struct WatchPage: View {
    @Environment(AppModel.self) private var app
    @State private var size = CGSize(width: 970, height: 750)
    // Here, not in the details: they leave the hierarchy while browsing, and comments should still be there on return.
    @State private var comments = CommentsModel()
    @State private var ambient = AmbientSampler()
    @AppStorage(AmbientSampler.settingKey) private var ambientEnabled = true
    /// Only while the picture is here: not in the floating player or fullscreen, where nothing would show it.
    private var ambientOn: Bool {
        ambientEnabled && app.expandedPlayer && app.playback.hasFirstFrame && !app.playback.audioOnlyInstalled && !app.playback.fullScreenMode
    }
    /// The glow only changes while the picture does and someone can see it: paused or hidden, the sampler rests and the glow stays.
    private var ambientSampling: Bool { ambientOn && app.playback.wantsToPlay && app.playback.playerWindowVisible && !app.stageScrolledAway }

    var body: some View {
        let playback = app.playback
        let stage = WatchLayout.stageSize(width: size.width, height: size.height, aspect: playback.videoAspectRatio)
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("watchTop")
                    // One native video host through navigation. Fullscreen is the video's own window
                    // (VideoFullscreen); this layout never changes for it.
                    PlayerStage(height: stage.height, availableWidth: stage.width)
                        .frame(width: stage.width, height: stage.height)
                        .clipShape(RoundedRectangle(cornerRadius: WatchLayout.cornerRadius, style: .continuous))
                        .animation(Motion.snappy, value: stage)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { app.playerFrame = $0 }
                        // Mostly scrolled out of view: the mini picture takes over, in the corner (MiniPicture).
                        .onGeometryChange(for: Bool.self, of: { $0.frame(in: .named(WatchLayout.scrollSpace)).maxY < 80 }) { away in
                            if away != app.stageScrolledAway { app.stageScrolledAway = away }
                        }
                        // Ambient mode: the picture's colours spill into the gutters. Only redrawn when the sampled frame changes.
                        .background {
                            if ambientOn { AmbientGlowView(sampler: ambient).padding(.horizontal, -60).padding(.top, -40).padding(.bottom, -24) }
                        }
                        .padding(.top, WatchLayout.stageTop)
                    // Kept while browsing, like the feed under it: rebuilding the page on each Back and return was the main hitch.
                    if playback.hasSelection {
                        WatchDetailsView(comments: comments, columnWidth: stage.width, pageHeight: size.height)
                            .modifier(DetailsEntrance())
                    }
                }.frame(maxWidth: .infinity, alignment: .top)
            }
            .coordinateSpace(name: WatchLayout.scrollSpace)
            .onChange(of: app.watchTopRequest) { _, _ in withAnimation(Motion.scroll) { reader.scrollTo("watchTop", anchor: .top) } }
            .modifier(WatchScrolling(reader: reader))
            // A new video, not a switch of the same one (quality, audio, a recovery): those keep your place.
            .onChange(of: playback.currentVideo?.id) { _, _ in reader.scrollTo("watchTop", anchor: .top) }
            .onChange(of: ambientOn, initial: true) { _, on in if !on { ambient.detach() } }
            .onChange(of: ambientSampling, initial: true) { _, on in if on { ambient.attach(playback.player, displayed: { [surfaces = playback.surfaces] in surfaces.host?.displayedBuffer() }) } else if ambientOn { ambient.suspend() } }
            .onChange(of: playback.currentVideo?.id) { _, _ in comments.reset() }
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
    }
}

/// Everything on the page that depends on whether it's showing, apart so that leaving a video doesn't rebuild the page.
private struct WatchScrolling: ViewModifier {
    let reader: ScrollViewProxy
    @Environment(AppModel.self) private var app
    func body(content: Content) -> some View {
        let expanded = app.expandedPlayer
        content
            .scrollDisabled(!expanded)
            .scrollIndicators(expanded ? .automatic : .hidden)
            // The page stays mounted while browsing; coming back starts at the picture, where the hero lands.
            .onChange(of: expanded) { _, shown in if shown { reader.scrollTo("watchTop", anchor: .top) } }
    }
}

/// After the hero lands, the details rise into place under it. Apart from the details, so that waiting on the flight
/// re-evaluates only this; offset and opacity only, and nothing moves under Reduce Motion.
private struct DetailsEntrance: ViewModifier {
    @Environment(AppModel.self) private var app
    @State private var shown = Motion.reduced
    private struct Phase: Equatable { let expanded: Bool, landing: Bool }

    func body(content: Content) -> some View {
        content
            .offset(y: shown ? 0 : 12)
            .opacity(shown ? 1 : 0)
            .task(id: Phase(expanded: app.expandedPlayer, landing: app.hero.headingForStage)) {
                if Motion.reduced { shown = true; return }
                if !app.expandedPlayer {
                    // Hidden again once the page has faded out, ready for the next arrival; a quick return keeps them.
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    shown = false
                } else if !app.hero.headingForStage && !shown {
                    do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                    withAnimation(Motion.settle) { shown = true }
                }
            }
    }
}

private struct WatchDetailsView: View {
    let comments: CommentsModel
    /// The picture's width: the details line up under it.
    let columnWidth: CGFloat
    let pageHeight: CGFloat
    @Environment(AppModel.self) private var app
    @AppStorage(PreferenceKey.cardWidth) private var cardWidth = CardSize.standard
    private var contentWidth: CGFloat { columnWidth }
    // From the page, not measured here: these rows have fixed widths, so what's measured here would keep them that wide.
    private var metrics: GridMetrics { GridMetrics(width: contentWidth, minimumCard: cardWidth) }

    var body: some View {
        let side = WatchLayout.sideColumn(width: columnWidth)
        // One layout that changes shape, not two: the reading column and the next column keep their identity (the description's
        // fold, the comments' place) as the window crosses the width.
        let layout = side == nil ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.section))
            : AnyLayout(HStackLayout(alignment: .top, spacing: WatchLayout.sideGap))
        layout {
            // Title, channel row and description share one reading column; comments follow them.
            VStack(alignment: .leading, spacing: Space.section) {
                VStack(alignment: .leading, spacing: Space.s16) {
                    WatchEssentials()
                    WatchDescription()
                }
                if app.playback.currentURL?.isFileURL != true, let video = app.playback.currentVideo {
                    CommentsSection(model: comments, video: video, pageHeight: pageHeight)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            // Beside a column, the reading column fills to it: a measure cap would leave a gap between the two.
            .environment(\.watchReadingWidth, side == nil ? WatchLayout.textWidth : .infinity)
            // Everything that might come next: beside what you're watching, level with its title, or below it on a narrow
            // window; never autoplayed.
            VStack(alignment: .leading, spacing: Space.section) {
                UpNextSection(width: side ?? contentWidth)
                if let side { relatedColumn(width: side) } else { related }
            }
            .frame(width: side, alignment: .topLeading)
        }
        .animation(Motion.fade, value: app.playback.related.isEmpty)
        .animation(Motion.fade, value: app.playback.info == nil)
        .padding(.top, Space.s16).padding(.bottom, Space.s32)
        .frame(width: columnWidth, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        // Links in the description and comments: a time seeks this video, a YouTube video, playlist or channel opens
        // here, anything else in the browser.
        .environment(\.openURL, OpenURLAction { url in
            switch LinkedText.destination(of: url) {
            case .seek(let seconds): app.playback.seek(to: seconds)
            case .video(let link): app.playback.open(link)
            case .playlist(let id): app.navigator.openPlaylist(Playlist(id: id, title: "Playlist"))
            case .channel(let id): app.navigator.browseChannel(Channel(id: id, title: "Channel"))
            case .browser: return .systemAction
            }
            return .handled
        })
    }

    /// More to watch beside the details: rows, the picture beside its text.
    @ViewBuilder private func relatedColumn(width: CGFloat) -> some View {
        let playback = app.playback
        let items = app.relatedToOffer
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.s16) {
                Text("More to watch").tubeHeading(.sectionTitle)
                RelatedGrid(videos: items.map(\.video), shape: GridShape(besideWidth: width))
            }
            .frame(width: width, alignment: .leading)
            .transition(.opacity)
        } else if playback.currentVideo != nil && playback.currentURL?.isFileURL != true && !playback.relatedLoaded && playback.hasFirstFrame {
            // The shape of what's coming: a few skeleton rows under the heading.
            VStack(alignment: .leading, spacing: Space.s16) {
                Text("More to watch").tubeHeading(.sectionTitle)
                ForEach(0..<3, id: \.self) { _ in PlaceholderRow(picture: WatchLayout.sidePicture) }
            }
            .accessibilityElement().accessibilityLabel("Finding more to watch")
        } else if playback.relatedFailed {
            relatedFailure
        }
    }

    private var relatedFailure: some View {
        HStack(spacing: Space.s8) {
            Text("Couldn’t load more to watch.").font(TubeStyle.meta).foregroundStyle(.secondary)
            Button("Try Again", action: app.playback.retryRelated).pageButtons()
        }
    }

    @ViewBuilder private var related: some View {
        // What's already queued shows above; a hidden channel or a video you dismissed stays out here too.
        let playback = app.playback
        let items = app.relatedToOffer
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: Space.s12) {
                Text("More to watch").tubeHeading(.sectionTitle)
                RelatedGrid(videos: items.map(\.video), shape: GridShape(cardWidth: metrics.cardWidth), columns: metrics.columns)
            }.transition(.opacity)
        } else if playback.currentVideo != nil && playback.currentURL?.isFileURL != true && !playback.relatedLoaded && playback.hasFirstFrame {
            // The shape of what's coming: one row of skeleton cards under the heading.
            VStack(alignment: .leading, spacing: Space.s12) {
                Text("More to watch").tubeHeading(.sectionTitle)
                HStack(alignment: .top, spacing: Space.gridColumn) {
                    ForEach(0..<metrics.columns, id: \.self) { _ in PlaceholderCard(width: metrics.cardWidth) }
                }
            }
            .accessibilityElement().accessibilityLabel("Finding more to watch")
        } else if playback.relatedFailed {
            relatedFailure
        }
    }
}

/// A side-column row's shape with no content, while More to watch loads.
private struct PlaceholderRow: View {
    let picture: CGFloat
    var body: some View {
        HStack(alignment: .top, spacing: Space.s12) {
            Radius.shape(Radius.card).fill(TubeStyle.placeholder).frame(width: picture, height: (picture * 9 / 16).rounded())
            VStack(alignment: .leading, spacing: Space.s6) {
                Radius.shape(Radius.chip).fill(TubeStyle.placeholder).frame(height: 12)
                Radius.shape(Radius.chip).fill(TubeStyle.placeholder).frame(width: 110, height: 12)
                Radius.shape(Radius.chip).fill(TubeStyle.placeholder.opacity(0.7)).frame(width: 80, height: 10)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct WatchEssentials: View {
    @Environment(\.watchReadingWidth) private var readingWidth
    @Environment(AppModel.self) private var app

    var body: some View {
        let playback = app.playback
        VStack(alignment: .leading, spacing: Space.s6) {
            if !playback.title.isEmpty {
                // Dimmed while the stage above says it couldn't play.
                Text(playback.title).tubeHeading(.pageTitle).lineLimit(2)
                    .foregroundStyle(playback.playbackFailure == nil ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true).help(playback.title).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let facts = facts
            if !facts.isEmpty { Text(facts).tubeFont(.body).foregroundStyle(.secondary).lineLimit(1) }
            if let video = playback.currentVideo {
                // One row while it fits; narrower, the actions go under the channel rather than squeezing its name.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s8) {
                        channel(video)
                        Spacer(minLength: Space.s8)
                        actions(video)
                    }
                    VStack(alignment: .leading, spacing: Space.s8) {
                        HStack(spacing: Space.s8) { channel(video) }
                        actions(video)
                    }
                }
                .padding(.top, Space.s6)
            }
        }
        // The reading column: the actions end where the title and description end.
        .frame(maxWidth: readingWidth, alignment: .leading)
    }

    /// "1.2M views · 3 days ago" — only facts the resolver actually returned.
    private var facts: String {
        let info = app.playback.info
        var parts: [String] = []
        if let views = info?.viewCount { parts.append(views.formatted(.number.notation(.compactName)) + (views == 1 ? " view" : " views")) }
        if let date = info?.published ?? app.playback.currentVideo?.timestamp.map({ Date(timeIntervalSince1970: $0) }) {
            parts.append(RelativeDateLabel.text(date.timeIntervalSince1970.rounded()))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func channel(_ video: FeedVideo) -> some View {
        let playback = app.playback, library = app.library
        // Opened by a link, from a channel not in the library: the suggestions' response names the owner's picture.
        let avatar = library.channel(forID: video.channelID)?.avatarURL ?? video.avatarURL ?? (playback.relatedLoaded ? YouTubeAccount.ownerAvatar(videoID: video.id) : nil)
        if avatar != nil || !playback.relatedLoaded {
            ChannelAvatar(size: 36, url: avatar)
        }
        Group {
            if let openChannel = app.channelAction(for: video) {
                Button(action: openChannel) { Text(video.channelTitle).frame(minHeight: TubeStyle.controlHeight).contentShape(Rectangle()) }.buttonStyle(.plain)
                    .tubeFont(.bodyEmphasis).help("Browse \(video.channelTitle)")
            } else { Text(video.channelTitle).tubeFont(.bodyEmphasis) }
        }.lineLimit(1).layoutPriority(1)
            .padding(.trailing, Space.s4)
        if !video.channelID.isEmpty { SubscriptionControl(channel: Channel(id: video.channelID, title: video.channelTitle)) }
    }

    /// What you can do with the video, at the column's trailing edge: the common action, and the rest in •••. What plays next is the
    /// Up next card's first row.
    private func actions(_ video: FeedVideo) -> some View {
        let library = app.library, queue = app.playbackLibrary
        return HStack(spacing: Space.s8) {
            let saved = app.library.isInWatchLater(video.id), changing = library.changingWatchLater.contains(video.id)
            Button { app.toggleWatchLater(video) } label: {
                Label {
                    Text(saved ? "Saved" : "Watch Later")
                } icon: {
                    if changing { ProgressView().controlSize(.mini).frame(width: 12, height: 12) }
                    else { Image(systemName: saved ? "bookmark.fill" : "bookmark").contentTransition(.symbolEffect(.replace)) }
                }
            }
            .disabled(changing)
            .help(saved ? "Remove from Watch Later" : "Save to Watch Later")
            // Everything else you can do with the video.
            Menu {
                Button("Copy Frame", action: app.playback.copyFrame).disabled(app.playback.audioOnlyInstalled)
                Button("Save Frame to Downloads", action: app.playback.saveFrame).disabled(app.playback.audioOnlyInstalled)
                Divider()
                Button("Copy Link") { app.copy(video.url) }
                Button("Copy Link at Current Time") { app.copy(app.linkAtCurrentTime(video)) }
                Button("Open on YouTube") { NSWorkspace.shared.open(app.linkAtCurrentTime(video)) }
                // The plain link: the menu is built with the page, so a time here would be when it was drawn, not now.
                ShareLink(item: video.url, subject: Text(video.title)) { Text("Share") }
                Divider()
                // The video playing isn't queued after itself: Next Video would point at it, and the end would replay it.
                if queue.isQueued(video.id) { Button("Remove from Up Next") { app.edits.toggleQueued(video) } }
                Button(queue.isWatched(video.id) ? "Mark as Unwatched" : "Mark as Watched") { app.edits.toggleWatched(video) }
            } label: {
                // Set as text, so the glyph takes a line's height and the button is as tall as its neighbour.
                Text(Image(systemName: "ellipsis"))
            }.menuIndicator(.hidden)
            .help("More actions").accessibilityLabel("More actions for \(video.title)")
        }
        .pageButtons()
        .fixedSize()
    }
}

private struct WatchDescription: View {
    @Environment(\.watchReadingWidth) private var readingWidth
    @Environment(AppModel.self) private var app
    @State private var expanded = false
    @State private var linkedDescription: (source: DescriptionSource, text: AttributedString)?

    private struct DescriptionSource: Equatable, Sendable {
        let videoID: String?
        let text: String
        let duration: Double?
    }
    @State private var previewHeight: CGFloat = 0
    @State private var foldedHeight: CGFloat = 0

    private func text(_ description: AttributedString) -> some View { Text(description).tubeFont(.reading) }

    var body: some View {
        let source = app.playback.info.flatMap { info in
            info.plainDescription.isEmpty ? nil : DescriptionSource(
                videoID: app.playback.currentVideo?.id, text: info.plainDescription, duration: info.duration
            )
        }
        Group {
            if let source {
                let linked = linkedDescription?.source == source ? linkedDescription?.text : nil
                description(linked ?? AttributedString(source.text), canMeasureOverflow: app.playback.hasFirstFrame)
            }
        }
            .task(id: source) {
                guard let source, linkedDescription?.source != source else { return }
                // Once per video, off the main actor; hashtags stay text, in the secondary colour.
                let worker = Task.detached(priority: .utility) {
                    var hashtag = AttributeContainer()
                    hashtag.swiftUI.foregroundColor = .secondary
                    return LinkedText.attributed(source.text, duration: source.duration, hashtag: hashtag)
                }
                let linked = await withTaskCancellationHandler(operation: { await worker.value },
                                                               onCancel: { worker.cancel() })
                guard !Task.isCancelled else { return }
                linkedDescription = (source, linked)
            }
            // The video, not the selection: switching quality reopens the same video and shouldn't fold the text.
            // Outside the condition: the text is gone (no info yet) at the moment the video changes.
            .onChange(of: app.playback.currentVideo?.id) { _, _ in
                expanded = false
            }
            #if DEV_HARNESS
            .onReceive(NotificationCenter.default.publisher(for: DevHarness.descriptionNotification)) { note in
                if let open = note.object as? Bool { expanded = open }
            }
            #endif
    }

    private func toggle() { withAnimation(Motion.snappy) { expanded.toggle() } }

    /// Plain text on the page, three lines of it until it's opened. Folded, a click anywhere on it opens it; open, the text is selectable.
    private func description(_ description: AttributedString, canMeasureOverflow: Bool) -> some View {
        let folds = expanded || (canMeasureOverflow && previewHeight > foldedHeight + 1)
        return VStack(alignment: .leading, spacing: 0) {
            text(description)
                .lineLimit(expanded ? nil : 3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) {
                    if canMeasureOverflow && !expanded {
                        text(description).lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { previewHeight = $0 }
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                    if !expanded { foldedHeight = $0 }
                }
                .overlay {
                    if folds && !expanded {
                        Color.clear.contentShape(Rectangle()).onTapGesture(perform: toggle).accessibilityHidden(true)
                    }
                }
            if folds { MoreButton(title: expanded ? "Show less" : "Show more", action: toggle) }
        }
        .frame(maxWidth: readingWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// "Show more", "Read more": the rest of some text, its words on the text's own edge.
struct MoreButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(title, action: action).buttonStyle(QuietButtonStyle(font: TubeStyle.metaEmphasis)).padding(.leading, -Space.s6)
    }
}

/// The queue's first videos on the page's one raised card, so what plays next stands apart from what might.
private struct UpNextSection: View {
    let width: CGFloat
    private static let picture: CGFloat = 112
    @Environment(AppModel.self) private var app
    private static let rowWidth: CGFloat = 320, spacing: CGFloat = Space.s8
    var body: some View {
        let current = app.playback.currentVideo?.id
        let queue = app.playbackLibrary.queue.filter { $0.id != current }
        if !queue.isEmpty {
            VStack(alignment: .leading, spacing: Space.s4) {
                // No count: the rows say what's there, and a number reads as something to work through.
                Text("Up next").tubeHeading(.sectionTitle).padding(.horizontal, Space.s6).padding(.vertical, Space.s4)
                // Six at most, and not lazy: see the rows under More to watch.
                let shown = Array(queue.prefix(6)), columns = max(1, Int((width - 12 + Self.spacing) / (Self.rowWidth + Self.spacing)))
                VStack(spacing: Space.s4) {
                    ForEach(Array(stride(from: 0, to: shown.count, by: columns)), id: \.self) { start in
                        HStack(alignment: .top, spacing: Self.spacing) {
                            ForEach(0..<columns, id: \.self) { column in
                                if start + column < shown.count { row(shown[start + column]).frame(maxWidth: .infinity) } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                            }
                        }
                    }
                }
            }
            .padding(Space.s6)
            .background(Surface.raised, in: Radius.shape(Radius.card))
            .videoDropTarget(.panel) { app.queueDropped($0) }
        }
    }

    private func row(_ video: FeedVideo) -> some View {
        UpNextRow(video: video, picture: Self.picture)
    }
}

/// A click plays it; a rest on it gets its stream ready first, as a card's does.
private struct UpNextRow: View {
    let video: FeedVideo
    let picture: CGFloat
    @Environment(AppModel.self) private var app
    @State private var intent: Task<Void, Never>?
    var body: some View {
        Button { app.play(video) } label: {
            HStack(alignment: .top, spacing: Space.s12) {
                CardPicture(video: video, width: picture, status: QueuePanel.status(video, app.playbackLibrary))
                VStack(alignment: .leading, spacing: Space.s2) {
                    Text(video.title).font(TubeStyle.bodyEmphasis).lineLimit(2).multilineTextAlignment(.leading)
                    Text(video.channelTitle).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }.padding(Space.s6)
        }
        .buttonStyle(RowHover(hovered: rest))
        .help(video.title)
        .contextMenu { VideoActions(video: video) }
        // No hover end comes for a row that goes away under the pointer.
        .onDisappear { if intent != nil { rest(false) } }
    }

    private func rest(_ inside: Bool) {
        intent?.cancel(); intent = nil
        guard inside else { app.playback.cancelPrefetch(video); return }
        intent = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Motion.dwellResolve))
            if !Task.isCancelled { app.playback.prefetch(video) }
        }
    }
}

extension EnvironmentValues {
    /// The watch page's reading measure: `WatchLayout.textWidth` in one column, the whole column beside the side column.
    @Entry var watchReadingWidth: CGFloat = WatchLayout.textWidth
}
