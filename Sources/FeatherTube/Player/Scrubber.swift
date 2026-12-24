import SwiftUI
import AppKit
import TubeCore

/// Chapter-segmented progress track. Playback progress is pushed straight into Core Animation
/// layers by the clock, so a tick never re-evaluates SwiftUI; hover and drag stay in SwiftUI.
struct Scrubber: View {
    struct LoopActions {
        let start: (Double) -> Void, end: (Double) -> Void, clear: () -> Void
    }
    let clock: PlaybackClock
    /// A draft (while dragging) or pending seek target that should be shown instead of the clock.
    let override: Double?
    let chapters: VideoChapters
    var heatmap: Heatmap? = nil
    var storyboard: Storyboard? = nil
    /// Sponsor segments, marked on the track so you can see what will be skipped.
    var sponsors: [SponsorSpan] = []
    var highlight: Double? = nil
    var loop = ABLoop()
    var loopActions: LoopActions? = nil
    let tint: Color
    let onScrub: (Double?) -> Void
    let onCommit: (Double) -> Void
    /// A two-finger swipe over the picture: the track lights up and the preview follows its target, as under the pointer.
    var gesture: PlayerModel.GestureScrub? = nil
    @State private var hoverX: CGFloat?
    @State private var dragging = false

    private var duration: Double { clock.duration }
    private var enabled: Bool { duration > 0 }
    private var swiping: Bool { gesture.map { !$0.lifted } ?? false }
    private var interactive: Bool { hoverX != nil || dragging || swiping }
    private var position: Double { override ?? clock.livePosition }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack(alignment: .leading) {
                if let heatmap, enabled {
                    // "Most replayed", drawn only while the pointer is on the track, as on YouTube.
                    HeatShape(heatmap: heatmap, duration: duration).fill(Color.white.opacity(0.2))
                        .frame(width: width, height: 22)
                        // A zero-height anchor lets it rise above the track without changing the scrubber's layout.
                        .frame(height: 0, alignment: .bottom).offset(y: -3)
                        .opacity(interactive ? 1 : 0).animation(Motion.fast, value: interactive)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                TrackLayer(clock: clock, chapters: chapters, sponsors: sponsors, highlight: highlight, loop: loop, tint: NSColor(tint),
                           hoverFraction: hoverX.map { min(1, max(0, $0 / width)) },
                           overrideFraction: enabled ? override.map { CGFloat(min(1, max(0, $0 / duration))) } : nil,
                           step: { direction in
                               guard enabled else { return }
                               onCommit(min(duration, max(0, clock.position + direction * 10)))
                           })
                    // A transform, so the track thickens without redrawing its segments' paths.
                    .scaleEffect(y: interactive ? 1.5 : 1)
                    .animation(Motion.fast, value: interactive)
                Circle().fill(tint).frame(width: 12, height: 12)
                    .scaleEffect(interactive && enabled ? 1 : Motion.press(0.5))
                    .opacity(interactive && enabled ? 1 : 0)
                    .animation(Motion.fast, value: interactive && enabled)
                    .offset(x: (enabled ? CGFloat(min(1, max(0, position / duration))) * width : 0) - 6)
                    .allowsHitTesting(false).accessibilityHidden(true)
                Group {
                    if let hoverX, enabled {
                        hoverLabel(at: hoverX, width: width).transition(.opacity)
                    } else if let gesture, swiping, enabled {
                        hoverLabel(at: CGFloat(min(1, max(0, gesture.target / duration))) * width, width: width, from: gesture.from).transition(.opacity)
                    }
                }.animation(Motion.fast, value: hoverX != nil || swiping)
            }
            .contentShape(Rectangle())
            .contextMenu {
                if let loopActions, enabled {
                    // Where the pointer is on the track, or the playhead if the menu came from the keyboard.
                    let at = hoverX.map { seconds(at: $0, width: width) } ?? clock.position
                    Button("Loop From Here") { loopActions.start(at) }
                    Button("Loop To Here") { loopActions.end(at) }
                    if !loop.isOff { Divider(); Button("Stop Looping", action: loopActions.clear) }
                }
            }
            .onContinuousHover { phase in
                guard enabled else { hoverX = nil; return }
                switch phase {
                case .active(let point): hoverX = point.x
                case .ended: hoverX = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard enabled else { return }
                dragging = true
                hoverX = value.location.x
                onScrub(seconds(at: value.location.x, width: width))
            }.onEnded { value in
                // The drag always ends, even when the track went inert under it (the queue moved on mid-drag): only the
                // seek is skipped. Released off the track, its preview goes too.
                let inside = value.location.x >= 0 && value.location.x <= width && abs(value.location.y) < 60
                dragging = false
                if !inside { hoverX = nil }
                onScrub(nil)
                guard enabled else { return }
                onCommit(seconds(at: value.location.x, width: width))
            })
        }
        .frame(height: 22)
        .onChange(of: interactive) { _, live in clock.setLive(live) }
        .onDisappear { clock.setLive(false) }
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        Double(min(1, max(0, x / width))) * duration
    }

    /// `from`: where a swipe started, so the label also says how far it has moved.
    @ViewBuilder private func hoverLabel(at x: CGFloat, width: CGFloat, from: Double? = nil) -> some View {
        let seconds = seconds(at: x, width: width)
        let chapter = chapters.index(at: seconds).map { chapters.chapters[$0].title }
        let tile = storyboard?.tile(at: seconds)
        let sponsor = sponsors.first { $0.range.contains(seconds) }
        VStack(spacing: 2) {
            if let storyboard, let tile {
                StoryboardFrame(board: storyboard, tile: tile).frame(width: 160, height: 90)
                    .clipShape(Radius.shape(Radius.chip)).padding(.bottom, Space.s4)
            }
            if let chapter { Text(chapter).font(TubeStyle.metaEmphasis).lineLimit(1).frame(maxWidth: tile == nil ? nil : 160) }
            if let sponsor {
                Text(ScrubLabel.sponsor(sponsor.label, skips: sponsor.skips)).font(TubeStyle.metaEmphasis)
                    .foregroundStyle(Color(nsColor: TrackView.sponsorColor))
            }
            HStack(spacing: Space.s6) {
                // Live: how far behind the edge, as the time row says it.
                Text(ScrubLabel.time(seconds, duration: duration, live: clock.isLive))
                    .foregroundStyle(chapter == nil ? .primary : .secondary)
                if let from { Text(ScrubLabel.offset(seconds, from: from)).foregroundStyle(.secondary) }
            }.font(TubeStyle.metaEmphasis.monospacedDigit())
        }
        .padding(.horizontal, tile == nil ? 8 : 4).padding(.top, tile == nil ? 5 : 4).padding(.bottom, 5)
        .floatingSurface(in: Radius.shape(Radius.control))
        .fixedSize()
        .alignmentGuide(.leading) { dimensions in
            // Keep the preview centered on the pointer without leaving the track.
            let half = dimensions.width / 2
            return -(min(max(x, half), width - half) - half)
        }
        // Rises from a zero-height anchor above the track (and the heat graph), whatever its height.
        .frame(height: 0, alignment: .bottom)
        .offset(y: heatmap == nil ? -12 : -28)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Segment midpoints joined by quadratic curves, closed along the bottom edge.
private struct HeatShape: Shape {
    let heatmap: Heatmap
    let duration: Double
    func path(in rect: CGRect) -> Path {
        let points = heatmap.segments.map {
            CGPoint(x: CGFloat(($0.start + $0.end) / 2 / duration) * rect.width, y: rect.maxY - CGFloat($0.value) * rect.height)
        }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: points.first?.y ?? rect.maxY))
        for (index, point) in points.enumerated() {
            let next = index + 1 < points.count ? points[index + 1] : CGPoint(x: rect.maxX, y: point.y)
            path.addQuadCurve(to: CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2), control: point)
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: points.last?.y ?? rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// One frame cropped from its storyboard sheet. While a new sheet loads, the loaded sheet's frame nearest the one asked
/// for stays up (its last going forward, its first going back: a nearby frame beats a blank box, but the same place in
/// another sheet is minutes away), and the neighbouring sheets are warmed in the shared image cache.
struct StoryboardFrame: View {
    let board: Storyboard
    let tile: Storyboard.Tile
    @State private var sheet: (url: URL, image: CGImage)?

    var body: some View {
        Group {
            if let sheet, let frame = board.frame(shownTile(from: sheet.url), in: sheet.image) { Image(decorative: frame, scale: 2).resizable().scaledToFill() }
            else { Color.black.opacity(0.35) }
        }
        .task(id: tile.sheet) {
            if let image = await loadArtwork(tile.sheet, pixels: 1280), !Task.isCancelled { sheet = (tile.sheet, image) }
            guard let index = board.sheets.firstIndex(where: { $0.url == tile.sheet }) else { return }
            for neighbour in [index + 1, index - 1] where board.sheets.indices.contains(neighbour) {
                _ = await loadArtwork(board.sheets[neighbour].url, pixels: 1280)
            }
        }
    }

    /// The tile to crop from the sheet that's loaded: the one asked for, or that sheet's edge toward it.
    private func shownTile(from loaded: URL) -> Storyboard.Tile {
        guard loaded != tile.sheet, let have = board.sheets.firstIndex(where: { $0.url == loaded }),
              let want = board.sheets.firstIndex(where: { $0.url == tile.sheet }) else { return tile }
        guard want > have else { return Storyboard.Tile(sheet: loaded, column: 0, row: 0) }
        let frames = Int(min(Double(board.columns * board.rows - 1), max(0, (board.sheets[have].duration - 0.001) / board.interval)))
        return Storyboard.Tile(sheet: loaded, column: frames % board.columns, row: frames / board.columns)
    }
}
