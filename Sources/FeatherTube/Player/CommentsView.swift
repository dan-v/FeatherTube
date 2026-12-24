import Observation
import SwiftUI
import TubeCore

/// One video's comments, read only when asked for. Nothing here runs until the section is opened.
@MainActor @Observable
final class CommentsModel {
    enum Phase { case idle, loading, ready, failed, turnedOff, unavailable }
    struct Row: Identifiable {
        let comment: VideoComment
        let text: AttributedString
        var id: String { comment.id }
    }
    /// How many rows before the end the next page is requested, so scrolling rarely reaches the spinner.
    private static let lookahead = 5
    private(set) var phase = Phase.idle
    private(set) var rows: [Row] = []
    private(set) var count: String?
    private(set) var reachedLimit = false
    private(set) var open = false
    /// YouTube's orders for this section (Top, Newest), from its first page, and which one the rows are in.
    private(set) var sorts: [CommentSort] = []
    private(set) var sortIndex = 0
    /// Another order was chosen: the rows already shown stay, dimmed, until the new first page replaces them.
    private(set) var resorting = false
    /// Threads whose replies were asked for, by comment ID.
    private(set) var threads: [String: Thread] = [:]
    struct Thread {
        var open = false
        var rows: [Row] = []
        var loading = false
        var failed = false
        fileprivate(set) var list = CommentList()
        /// YouTube has another page of this thread ("Show more replies").
        var hasMore: Bool { list.next != nil }
    }
    @ObservationIgnored private var list = CommentList()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var replyTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var firstPageRead = false
    /// Where the first page comes from: nil for the watch page's own opening, or a chosen order's token.
    @ObservationIgnored private var startToken: String?

    #if DEV_HARNESS
    /// The model the page last used; not set in `init`, since `@State` makes throwaway instances.
    static weak var shown: CommentsModel?
    var devSummary: String {
        let order = sorts.indices.contains(sortIndex) ? sorts[sortIndex].title : "-"
        return "phase=\(phase) open=\(open) rows=\(rows.count) count=\(count ?? "-") sort=\(order) of [\(sorts.map(\.title).joined(separator: ","))] resorting=\(resorting) first=\(rows.first.map { String($0.comment.text.prefix(40)) } ?? "-")"
    }
    #endif

    /// The video changed: anything in flight belongs to the old one.
    func reset() {
        task?.cancel(); task = nil
        list = CommentList(); firstPageRead = false; startToken = nil
        phase = .idle; rows = []; count = nil; reachedLimit = false; open = false
        sorts = []; sortIndex = 0; resorting = false
        dropThreads()
    }

    private func dropThreads() {
        replyTasks.values.forEach { $0.cancel() }
        replyTasks = [:]; threads = [:]
    }

    /// Shows or hides a thread's replies; the first page is read the first time it opens.
    func toggleReplies(_ comment: VideoComment, duration: Double?) {
        var thread = threads[comment.id] ?? Thread()
        thread.open.toggle()
        threads[comment.id] = thread
        if thread.open && thread.rows.isEmpty { loadReplies(comment, duration: duration) }
    }

    /// The thread's first page, or its next one ("Show more replies"), or the failed one again.
    func loadReplies(_ comment: VideoComment, duration: Double?) {
        guard var thread = threads[comment.id], !thread.loading,
              let token = thread.rows.isEmpty ? comment.repliesToken : thread.list.next else { return }
        thread.loading = true; thread.failed = false
        threads[comment.id] = thread
        let id = comment.id
        replyTasks[id] = Task { [weak self] in
            do {
                let page = try await YouTubeAccount.replies(token: token)
                let linked = await Task.detached(priority: .userInitiated) {
                    page.comments.map { Row(comment: $0, text: LinkedText.attributed($0.text, duration: duration)) }
                }.value
                guard !Task.isCancelled else { return }
                self?.finishReplies(id, page, linked)
            } catch {
                guard !Task.isCancelled else { return }
                self?.threads[id]?.loading = false
                self?.threads[id]?.failed = true
            }
        }
    }

    private func finishReplies(_ id: String, _ page: CommentPage, _ linked: [Row]) {
        guard var thread = threads[id] else { return }
        let before = thread.list.comments.count
        thread.list.append(page)
        let added = Set(thread.list.comments[before...].map(\.id))
        thread.rows += linked.filter { added.contains($0.id) }
        thread.loading = false
        withAnimation(Motion.fade) { threads[id] = thread }
        replyTasks[id] = nil
    }

    /// Reads the section again from the start in another of YouTube's orders.
    func choose(sort index: Int, video: FeedVideo, duration: Double?) {
        guard index != sortIndex, sorts.indices.contains(index) else { return }
        task?.cancel(); task = nil
        list = CommentList(); firstPageRead = false; startToken = sorts[index].token
        sortIndex = index; reachedLimit = false
        resorting = !rows.isEmpty
        dropThreads()
        phase = .idle
        load(video: video, duration: duration)
    }

    func toggle(video: FeedVideo, duration: Double?) {
        open.toggle()
        guard open else { return }
        // A section already known to be closed has its answer in the response the suggestions came from.
        if phase == .idle, !firstPageRead, let known = YouTubeAccount.knownClosedComments(videoID: video.id) {
            firstPageRead = true; phase = known == .turnedOff ? .turnedOff : .unavailable
        } else if phase == .idle || (phase == .failed && rows.isEmpty) { load(video: video, duration: duration) }
    }

    /// Called as rows come on screen. A failed page waits for Retry rather than asking again on every scroll.
    func rowAppeared(at index: Int, video: FeedVideo, duration: Double?) {
        if phase == .ready, index >= rows.count - Self.lookahead { load(video: video, duration: duration) }
    }

    func load(video: FeedVideo, duration: Double?) {
        #if DEV_HARNESS
        Self.shown = self
        #endif
        guard phase != .loading, !firstPageRead || list.next != nil else { return }
        phase = .loading
        let token = firstPageRead ? list.next : startToken, id = video.id
        task = Task { [weak self] in
            do {
                let page = try await YouTubeAccount.comments(videoID: id, token: token)
                // Link detection over each comment: small, but twenty at a time, and this is a scroll path.
                let linked = await Task.detached(priority: .userInitiated) {
                    page.comments.map { Row(comment: $0, text: LinkedText.attributed($0.text, duration: duration)) }
                }.value
                guard !Task.isCancelled else { return }
                self?.finish(page, linked)
            } catch {
                guard !Task.isCancelled, let self else { return }
                // A new order that couldn't load mustn't leave the old one's rows under its name.
                if resorting { resorting = false; rows = [] }
                phase = .failed
            }
        }
    }

    private func finish(_ page: CommentPage, _ linked: [Row]) {
        firstPageRead = true
        switch page.availability {
        case .turnedOff: phase = .turnedOff
        case .unavailable: phase = .unavailable
        case .open:
            let before = list.comments.count
            list.append(page)
            let added = Set(list.comments[before...].map(\.id))
            if !page.sorts.isEmpty {
                sorts = page.sorts
                sortIndex = page.sorts.firstIndex(where: \.selected) ?? min(sortIndex, page.sorts.count - 1)
            }
            let fresh = linked.filter { added.contains($0.id) }
            // The first page fades in where the opening left room, or over the old order's rows; later ones arrive out of view.
            if resorting {
                withAnimation(Motion.fade) { rows = fresh; resorting = false }
            } else {
                withAnimation(rows.isEmpty ? Motion.fade : nil) { rows += fresh }
            }
            count = list.count; reachedLimit = list.reachedLimit
            phase = .ready
        }
    }
}

struct CommentsSection: View {
    @Environment(\.watchReadingWidth) private var readingWidth
    let model: CommentsModel
    let video: FeedVideo
    /// The scroll view's height, for working out how much of the page is still showing below the heading.
    let pageHeight: CGFloat
    @Environment(AppModel.self) private var app
    /// Written on every scrolled frame and read on a click, so it isn't state.
    @State private var measures = Measures()
    /// While set, the comments take exactly this height. See `toggle`.
    @State private var room: CGFloat?
    @State private var moving: UUID?
    /// The clip is closing; the rows stay until it has.
    @State private var closing = false

    @MainActor private final class Measures { var headerBottom: CGFloat = 0; var content: CGFloat = 0 }
    private static let spacing: CGFloat = 16
    /// When the opening spring is close enough to rest that the page can stop holding it.
    private static let settle: TimeInterval = 0.4

    private var duration: Double? { app.playback.player.currentItem?.duration.seconds.nonNaN ?? video.duration }

    /// A page of comments is well over a thousand points tall. A spring over that distance takes what's below it off
    /// screen in two or three frames, however it's animated, so what's below travels only as far as the window's edge:
    /// the comments are revealed by a clip that moves with it, then take their real height out of sight. Closing is the
    /// same in reverse. Room opens on the click rather than when the network answers, and new rows fade in there.
    private func toggle() {
        if Motion.reduced { model.toggle(video: video, duration: duration); room = nil; return }
        let visible = max(0, pageHeight - measures.headerBottom)
        let id = UUID()
        moving = id
        if model.open {
            closing = true
            // Out of sight: what's below moves up to the window's edge, then the clip closes on it.
            room = min(measures.content, visible)
            DispatchQueue.main.async { withAnimation(Motion.snappy) { room = 0 } }
        } else {
            room = 0
            model.toggle(video: video, duration: duration)
            let travels = model.phase == .loading || !model.rows.isEmpty
            DispatchQueue.main.async { withAnimation(Motion.snappy) { room = travels ? visible : nil } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) {
            guard moving == id else { return }
            moving = nil
            if closing { closing = false; room = nil; model.toggle(video: video, duration: duration) } else { release() }
        }
    }

    /// Everything below is out of sight unless the comments turned out shorter than the window, when it comes back up.
    private func release() {
        guard room != nil, model.open, moving == nil, model.phase != .loading || !model.rows.isEmpty else { return }
        withAnimation(Motion.snappy) { room = nil }
    }

    var body: some View {
        let showing = model.open && !closing
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: Space.s16) {
                header(showing: showing)
                Spacer(minLength: 0)
                if showing && model.sorts.count > 1 {
                    Picker("Sort comments", selection: Binding(get: { model.sortIndex }, set: { model.choose(sort: $0, video: video, duration: duration) })) {
                        ForEach(model.sorts.indices, id: \.self) { Text(model.sorts[$0].title).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                        .id(model.sorts.map(\.title))
                        .transition(.opacity)
                }
            }
            .animation(Motion.fade, value: showing && model.sorts.count > 1)
            if model.open {
                // The gap under the heading is inside the clip, so nothing is left to jump when it closes.
                content.padding(.top, Self.spacing)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { measures.content = $0 }
                    .frame(height: room, alignment: .top).clipped()
            }
        }
        .onChange(of: model.phase) { _, _ in release() }
        .onChange(of: video.id) { _, _ in moving = nil; closing = false; room = nil }
        #if DEV_HARNESS
        .onReceive(NotificationCenter.default.publisher(for: DevHarness.commentsNotification)) { note in
            guard let args = note.object as? [String] else { return }
            let number = args.dropFirst().first.flatMap(Int.init) ?? 0
            switch args.first {
            case "open": if !model.open { toggle() }
            case "sort": model.choose(sort: number, video: video, duration: duration)
            case "replies": if model.rows.indices.contains(number) { model.toggleReplies(model.rows[number].comment, duration: duration) }
            case "more": if model.rows.indices.contains(number) { model.loadReplies(model.rows[number].comment, duration: duration) }
            default: break
            }
        }
        #endif
        .frame(maxWidth: readingWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func header(showing: Bool) -> some View {
        Button(action: toggle) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s6) {
                Text("Comments").tubeHeading(.sectionTitle)
                if let count = model.count { Text(count).font(TubeStyle.meta.monospacedDigit()).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(Icon.small).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(showing ? 90 : 0))
                    .animation(Motion.snappy, value: showing)
            }
            .padding(.horizontal, Space.s6).padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowHover())
        .padding(.horizontal, -Space.s6).padding(.vertical, -Space.s2)
        .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(WatchLayout.scrollSpace)).maxY }) { measures.headerBottom = $0 }
        .help(showing ? "Hide comments" : "Show comments")
        .accessibilityValue(showing ? "Shown" : "Hidden")
    }

    @ViewBuilder private var content: some View {
        LazyVStack(alignment: .leading, spacing: Space.s16) {
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                CommentRow(row: row, model: model, duration: duration).onAppear { model.rowAppeared(at: index, video: video, duration: duration) }
            }
            .opacity(model.resorting ? 0.4 : 1)
            .animation(Motion.fade, value: model.resorting)
            // A fast scroll can jump over every row near the end; this catches it.
            status.onAppear { model.rowAppeared(at: model.rows.count, video: video, duration: duration) }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .loading:
            if model.rows.isEmpty { InlineProgress(text: "Loading comments…") } else { ProgressView().controlSize(.small) }
        case .failed:
            // As the feeds' load-more failures: the banner and its pill, not a line of grey text.
            InlineBanner(text: model.rows.isEmpty ? "Comments couldn’t be loaded." : "More comments couldn’t be loaded.") {
                Button("Try Again") { model.load(video: video, duration: duration) }
            }
        case .turnedOff: quiet("Comments are turned off for this video.")
        case .unavailable: quiet("Comments aren’t available for this video.")
        case .ready:
            if model.rows.isEmpty { quiet("No comments yet.") }
            else if model.reachedLimit { quiet("Showing the first \(CommentList.limit) comments.") }
            else { Color.clear.frame(height: 1) }
        case .idle: EmptyView()
        }
    }

    private func quiet(_ text: String) -> some View { Text(text).font(TubeStyle.meta).foregroundStyle(.secondary) }
}

private struct CommentRow: View {
    let row: CommentsModel.Row
    let model: CommentsModel
    let duration: Double?
    /// A reply, inside its thread: a smaller picture and no replies of its own.
    var reply = false
    @State private var unfolded = false
    @State private var foldedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    /// Whether the fold actually cut anything, at this width with these glyphs.
    private var cut: Bool { fullHeight > foldedHeight + 1 }

    var body: some View {
        let comment = row.comment
        HStack(alignment: .top, spacing: Space.s8) {
            ChannelAvatar(size: reply ? 24 : 28, url: comment.avatarURL)
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) { details }
                    .accessibilityElement(children: .combine)
                if !reply, comment.repliesToken != nil, let label = comment.repliesLabel { replies(label) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var details: some View {
        let comment = row.comment
        // With its thread to open, the reply count is the disclosure's label instead.
        let counts = comment.repliesToken != nil && !reply ? comment.likesLabel ?? "" : comment.engagement
        if comment.pinned {
            Label("Pinned", systemImage: "flag.fill").labelStyle(CommentMarkStyle())
                .font(TubeStyle.meta).foregroundStyle(.secondary)
        }
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            // The channel's own words, as YouTube marks them: the name on a quiet capsule.
            Text(comment.author).font(TubeStyle.metaEmphasis).lineLimit(1)
                .padding(.horizontal, comment.byCreator ? Space.s6 : 0).padding(.vertical, comment.byCreator ? 1 : 0)
                .background { if comment.byCreator { Capsule().fill(Fill.selected) } }
            Text(comment.age).font(TubeStyle.meta).foregroundStyle(.secondary).lineLimit(1)
        }
        Text(row.text).tubeFont(.reading)
            .lineLimit(unfolded ? nil : VideoComment.foldedLines)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            // Measured only for text that could reach the fold at any width, a small share of rows.
            .background(alignment: .topLeading) { if comment.mayFold && !unfolded { fullTextProbe } }
        if cut && !unfolded {
            MoreButton(title: "Read more") { unfolded = true }
        }
        if !counts.isEmpty || comment.hearted {
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                if !counts.isEmpty { Text(counts) }
                if comment.hearted { Label("Hearted by the creator", systemImage: "heart.fill").labelStyle(CommentMarkStyle()) }
            }
            .font(TubeStyle.meta).foregroundStyle(.secondary).padding(.top, 1)
        }
    }

    /// "› 12 replies", and once open, the thread's replies under it, a page at a time.
    @ViewBuilder private func replies(_ label: String) -> some View {
        let thread = model.threads[row.comment.id]
        let open = thread?.open == true
        Button { model.toggleReplies(row.comment, duration: duration) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.s4) {
                Image(systemName: "chevron.right").font(Icon.small)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .animation(Motion.snappy, value: open)
                Text(label)
            }
            .font(TubeStyle.metaEmphasis).foregroundStyle(.secondary)
            .padding(.horizontal, Space.s6).padding(.vertical, Space.s2)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowHover())
        .padding(.horizontal, -Space.s6).padding(.top, Space.s2)
        .help(open ? "Hide replies" : "Show replies")
        .accessibilityValue(open ? "Shown" : "Hidden")
        if open, let thread {
            VStack(alignment: .leading, spacing: Space.s12) {
                ForEach(thread.rows) { CommentRow(row: $0, model: model, duration: duration, reply: true) }
                if thread.loading {
                    InlineProgress(text: thread.rows.isEmpty ? "Loading replies…" : "Loading more replies…")
                } else if thread.failed {
                    InlineBanner(text: "Replies couldn’t be loaded.") {
                        Button("Try Again") { model.loadReplies(row.comment, duration: duration) }
                    }
                } else if thread.hasMore {
                    MoreButton(title: "Show more replies") { model.loadReplies(row.comment, duration: duration) }
                }
            }
            .padding(.top, Space.s8)
            .transition(.opacity)
        }
    }

    private var fullTextProbe: some View {
        // Both are needed: which height reports first isn't defined.
        ZStack(alignment: .topLeading) {
            Text(row.text).tubeFont(.reading).lineLimit(VideoComment.foldedLines).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { foldedHeight = $0 }
            Text(row.text).tubeFont(.reading).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { fullHeight = $0 }
        }.hidden()
    }
}

/// A pinned or hearted mark: the glyph at `Icon.small`, 4 before its words.
private struct CommentMarkStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s4) { configuration.icon.font(Icon.small); configuration.title }
    }
}

private extension Double {
    var nonNaN: Double? { isFinite ? self : nil }
}
