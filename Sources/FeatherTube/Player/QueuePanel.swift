import SwiftUI
import TubeCore

/// Up Next, the queue's popover (U in the grid, ⌘U anywhere): click a row to play it, drag a row by its handle to reorder,
/// drag cards in from any feed. Its header says when the queue will be done at the current speed.
struct QueuePanel: View {
    let library: PlaybackLibrary
    @Bindable var playback: PlayerModel
    /// A dropped link's video: loaded metadata, or resolved without interrupting playback.
    let resolve: (String) async throws -> FeedVideo
    let play: (FeedVideo) -> Void
    let clear: () -> Void
    let arrange: ([FeedVideo], String) -> Void
    /// Out of the queue, with ⌘Z to put it back where it was.
    let remove: (FeedVideo) -> Void
    /// To this place, with ⌘Z to move it back.
    let move: (FeedVideo, Int) -> Void
    /// At the end, with ⌘Z to take them out. False when there wasn't room for them all.
    let enqueue: ([FeedVideo]) -> Bool
    @State private var resolvingLinks = false
    /// The row the keyboard is on: ↑ ↓ move it, Return plays, ⌥↑ ⌥↓ move the video, Delete takes it out.
    @State private var selected: String?
    @FocusState private var listFocused: Bool
    @State private var linkError: String?
    @State private var hovered: String?
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s8) {
                Text("Up Next").tubeHeading(.sectionTitle)
                if !library.queue.isEmpty, let summary {
                    Text(summary).font(TubeStyle.meta.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: Space.s8)
                // "Play Next" elsewhere puts a video first; this starts the first one now.
                if let next = library.nextVideo {
                    Button("Play") { play(next) }.primaryButton()
                        .help("Play Up Next")
                }
            }.padding(.horizontal, Space.panel).frame(height: 44)
            TubeStyle.line.frame(height: 1)
            if library.queue.isEmpty {
                PageMessage(symbol: "list.bullet", detail: "Press Q on a selected video, choose Add to Up Next in a video’s menu, or drag a video here.", size: .compact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $selected) {
                    ForEach(Array(library.queue.enumerated()), id: \.element.id) { index, video in row(video, index: index).tag(video.id) }
                        .onMove { offsets, destination in
                            // The list's offsets (before the move) to each moved video's final place, through `move`, so ⌘Z undoes it.
                            let original = library.queue, moved = offsets.filter(original.indices.contains).map { original[$0] }
                            let kept = original.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
                            let insertion = min(kept.count, max(0, destination - offsets.filter { $0 < destination }.count))
                            for (step, video) in moved.enumerated() { move(video, insertion + step) }
                        }
                }.listStyle(.inset).scrollContentBackground(.hidden)
                    .animation(Motion.move, value: library.queue.map(\.id))
                    .focused($listFocused)
                    // Open, the keys are the list's: the first row, or where it was.
                    .onAppear { if selected.map(library.isQueued) != true { selected = library.queue.first?.id }; listFocused = true }
                    // Held down, these are done once: Delete would empty the list. (Backspace comes as this, not as `.delete`.)
                    .onKeyPress(keys: [.return, "\u{7F}", .deleteForward], phases: .repeat) { _ in .handled }
                    .onKeyPress(.return, phases: .down) { _ in guard let video = selectedVideo else { return .ignored }; play(video); return .handled }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        // ⌥ alone among the keys a person holds (arrows also carry the numeric-pad flag).
                        guard press.modifiers.contains(.option), press.modifiers.isDisjoint(with: [.command, .shift, .control]), let video = selectedVideo, let index = library.queue.firstIndex(of: video) else { return .ignored }
                        let to = index + (press.key == .upArrow ? -1 : 1)
                        guard library.queue.indices.contains(to) else { return .handled }
                        move(video, to)
                        return .handled
                    }
                    .onDeleteCommand { if let video = selectedVideo { removing(video) } }
            }
            if resolvingLinks { InlineProgress(text: "Adding link…").padding(Space.s8) }
            if let linkError {
                InlineBanner(text: linkError, dismiss: { self.linkError = nil }) { EmptyView() }.padding(Space.s8)
            }
            TubeStyle.line.frame(height: 1)
            HStack(spacing: Space.s8) {
                Toggle("Keep playing Up Next", isOn: $playback.continuesQueue).toggleStyle(.switch).controlSize(.mini)
                    .font(TubeStyle.meta)
                    .help("When a video finishes, play the next one here")
                Spacer()
                Button { arrange(library.queue.shuffled(), "Shuffle Up Next") } label: { Image(systemName: "shuffle") }
                    .buttonStyle(QuietButtonStyle()).disabled(library.queue.count < 2)
                    .help("Shuffle (⌘Z undoes it)").accessibilityLabel("Shuffle Up Next")
                Button("Clear", action: clear).buttonStyle(QuietButtonStyle(font: TubeStyle.meta))
                    .disabled(library.queue.isEmpty).help("Remove every video from Up Next (⌘Z brings them back)")
            }.padding(.horizontal, Space.panel).frame(height: 40)
        }
        .background(TubeStyle.canvas)
        .overlay { if dropTargeted { DropHighlight(look: .panel) } }
        .dropDestination(for: URL.self) { urls, _ in
            // A card or row from the app's own lists: queued as it is.
            if let videos = DragPayload.videos {
                DragPayload.end()
                if !enqueue(videos) { linkError = PlaybackLibrary.full }
                return true
            }
            let ids = Array(DroppedLinks.videoIDs(urls: urls).prefix(20))
            guard !ids.isEmpty, !resolvingLinks else { return false }
            resolvingLinks = true; linkError = nil
            Task { @MainActor in
                defer { resolvingLinks = false }
                let epoch = PremiumSession.generation
                for id in ids {
                    guard !Task.isCancelled, epoch == PremiumSession.generation else { return }
                    guard !library.isQueued(id) else { continue }
                    guard !library.queueIsFull else {
                        linkError = PlaybackLibrary.full
                        return
                    }
                    do {
                        let video = try await resolve(id)
                        guard !library.isQueued(id) else { continue }
                        guard enqueue([video]) else { return }
                    } catch is CancellationError { return }
                    catch { linkError = FailureMessage.summary(error.localizedDescription) }
                }
            }
            return true
        } isTargeted: { dropTargeted = $0 }
    }

    /// Its place (a drag handle under the pointer, so reordering shows how it's done), the video, then on hover Play Next
    /// (to the top) and ×. The keyboard's row is marked as ⌘K's is. The list's own mark is a slab of the accent, which hid a picture's
    /// red line; the row covers it, and names its colours because the list turns that row's words white.
    private func row(_ video: FeedVideo, index: Int) -> some View {
        let hovering = hovered == video.id, chosen = selected == video.id
        return HStack(spacing: Space.s8) {
            ZStack {
                Text(String(index + 1)).font(TubeStyle.meta.monospacedDigit()).opacity(hovering ? 0 : 1)
                Image(systemName: "line.3.horizontal").font(Icon.small).opacity(hovering ? 1 : 0)
                    .help("Drag to reorder")
            }
            .foregroundStyle(Self.quiet).frame(width: 16).accessibilityHidden(true)
            // The title runs to the row's edge; under the pointer it makes way for the buttons without wrapping anew.
            Button { play(video) } label: { rowLabel(video).mask { titleMask(hiding: hovering ? (index > 0 ? 2 : 1) : 0) } }.buttonStyle(.plain)
                .help("Play \(video.title)")
                .accessibilityLabel([String(index + 1), video.title, video.channelTitle].joined(separator: ", "))
                // Reordering without a drag: VoiceOver's actions on the row, one place at a time.
                .accessibilityActions {
                    if index > 0 { Button("Move Up") { move(video, index - 1) } }
                    if index < library.queue.count - 1 { Button("Move Down") { move(video, index + 1) } }
                }
        }
        .overlay(alignment: .trailing) { HStack(spacing: 0) {
            if index > 0 {
                Button { move(video, 0) } label: { Image(systemName: "arrow.up.to.line") }
                    .buttonStyle(QuietButtonStyle(font: Icon.small)).revealed(hovering)
                    .help("Play next: move to the top").accessibilityLabel("Play \(video.title) next")
            }
            Button { removing(video) } label: { Image(systemName: "xmark") }
                .buttonStyle(QuietButtonStyle(font: Icon.small)).revealed(hovering)
                .help("Remove from Up Next").accessibilityLabel("Remove \(video.title) from Up Next")
        } }
        .padding(.vertical, 5)
        .foregroundStyle(Color(nsColor: .labelColor))
        .onHover { hovered = $0 ? video.id : (hovered == video.id ? nil : hovered) }
        .listRowBackground(ZStack {
            TubeStyle.canvas
            Radius.shape(Radius.control).fill(chosen ? Fill.selected : hovering ? Fill.hover : .clear).padding(.horizontal, Space.s6)
        })
        .listRowSeparator(.hidden)
        .contextMenu {
            Button("Play Now") { play(video) }
            Button("Play Next") { move(video, 0) }
            Button("Move to Last") { move(video, library.queue.count - 1) }
            Divider()
            Button(playback.stopAfterQueuedID == video.id ? "Don’t Stop After This One" : "Stop After This One") {
                playback.stopAfterQueuedID = playback.stopAfterQueuedID == video.id ? nil : video.id
            }
            Divider()
            Button("Remove from Up Next") { removing(video) }
        }
    }

    /// All of the row but what this many buttons at its end cover.
    private func titleMask(hiding buttons: Int) -> some View {
        HStack(spacing: 0) {
            Rectangle()
            if buttons > 0 {
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: Space.s16)
                Color.clear.frame(width: CGFloat(buttons) * TubeStyle.controlHeight)
            }
        }
    }

    private static let quiet = Color(nsColor: .secondaryLabelColor)
    private var selectedVideo: FeedVideo? { selected.flatMap { id in library.queue.first { $0.id == id } } }

    /// Taken out; the keyboard moves on to the row that takes its place.
    private func removing(_ video: FeedVideo) {
        if selected == video.id { selected = GridFocus.selection(after: video.id, in: library.queue.map(\.id), current: selected) }
        if playback.stopAfterQueuedID == video.id { playback.stopAfterQueuedID = nil }
        remove(video)
    }

    /// A queue row's picture status: everything the cards show but the Queued chip, which every row would wear.
    @MainActor static func status(_ video: FeedVideo, _ library: PlaybackLibrary) -> CardStatus {
        var status = CardStatus(video.id, library: library)
        status.queued = false
        return status
    }

    private func rowLabel(_ video: FeedVideo) -> some View {
        HStack(spacing: Space.s12) {
            // The cards' picture: its progress bar (the whole width once watched) and LIVE (every row is queued, so not that chip).
            CardPicture(video: video, width: 96, status: Self.status(video, library))
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(video.title).font(TubeStyle.bodyEmphasis).lineLimit(2).help(video.title)
                Group {
                    Text(video.channelTitle)
                    if playback.stopAfterQueuedID == video.id { Label("Stops after this one", systemImage: "stop.circle") }
                }.font(TubeStyle.meta).foregroundStyle(Self.quiet).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.contentShape(Rectangle())
    }

    /// How long it all takes ("48 min"), at each video's speed and from where it was left. No count and no clock time it'll be
    /// done by: those read as a to-do list and a deadline.
    private var summary: String? {
        let total = WatchTime.total(library.queue, rate: playback.rate(for:), resume: library.resumePosition(for:))
        return total > 0 ? WatchTime.label(total) : nil
    }
}
