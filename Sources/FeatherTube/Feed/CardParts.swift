import SwiftUI
import TubeCore

/// Relative dates are read for every card that scrolls in, and formatting one is slow; they only change by the minute.
@MainActor
enum RelativeDateLabel {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter(); formatter.dateTimeStyle = .named; formatter.unitsStyle = .full
        return formatter
    }()
    private static var cache: [Double: String] = [:]
    private static var minute = 0.0

    static func text(_ timestamp: Double) -> String {
        let now = Date().timeIntervalSince1970, current = (now / 60).rounded(.down)
        if current != minute { cache.removeAll(keepingCapacity: true); minute = current }
        if let cached = cache[timestamp] { return cached }
        let label = formatter.localizedString(for: Date(timeIntervalSince1970: timestamp), relativeTo: Date(timeIntervalSince1970: now))
        cache[timestamp] = label
        return label
    }

    /// When a video was `watched`, for this Mac's own History; else when it came out, unless the page leaves that out.
    static func text(for video: FeedVideo, watched: Date? = nil, published: Bool = true) -> String? {
        if let watched { return text(watched.timeIntervalSince1970.rounded()) }
        if video.live == true { return "live now" }
        return published ? video.timestamp.map(text) : nil
    }
}

/// What a card says about you and its video at rest: watched, how far in, or waiting in Up Next.
struct CardStatus: Equatable {
    var watched = false
    /// The bar's fill, 0–1: 1 once watched, the resume point while partly watched, nil with nothing to show.
    var progress: Float?
    var queued = false

    init() {}
    /// Read from the library's narrow facts (`watchedIDs`, `progress`, `queuedIDs`), which change only when a card would look
    /// different, never while a video plays.
    @MainActor init(_ id: String, library: PlaybackLibrary) {
        watched = library.isWatched(id)
        progress = watched ? 1 : library.progress[id]
        queued = library.isQueued(id)
    }
}

/// The thumbnail with its chips and corners. Watched pictures keep their colour (History is all watched): the full bar says
/// it, once (a ✓ on top of it said it twice), and a partly watched one has its bar to the resume point.
struct CardPicture: View {
    let video: FeedVideo
    let width: CGFloat
    var status = CardStatus()
    var body: some View {
        // A small picture (a list row's) takes the small radius and the badge-sized chips.
        let small = width < 130, chipFont = small ? TubeStyle.badge : TubeStyle.duration
        let inset = small ? Space.s4 : Space.chipInset
        Thumbnail(videoID: video.id, url: video.thumbnailURL, pixels: GridMetrics.thumbnailPixels(cardWidth: width), clips: false)
            .frame(width: width, height: (width * 9 / 16).rounded())
            // Only cards that need them carry chips and a bar; nothing new on the rest.
            .overlay(alignment: .bottomTrailing) {
                if video.live == true {
                    Chip(text: "LIVE", style: .live, font: chipFont).padding(inset)
                        .accessibilityLabel("Live now")
                } else if let duration = video.duration {
                    Chip(text: PlaybackTime.format(duration), font: chipFont).padding(inset)
                }
            }
            .overlay(alignment: .bottomLeading) { if let progress = status.progress { CardProgressBar(fraction: progress, width: width) } }
            .clipShape(Radius.shape(small ? Radius.control : Radius.card))
    }
}

/// How far in you are, along the picture's foot: the accent (playback position) over a dark track, 3 pt.
/// Drawn as two fixed rectangles: no layout to measure while a row scrolls in.
struct CardProgressBar: View {
    let fraction: Float
    let width: CGFloat
    static let height: CGFloat = 3
    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(.black.opacity(0.45))
            Rectangle().fill(TubeStyle.accent).frame(width: (width * CGFloat(min(1, max(0, fraction)))).rounded())
        }
        .frame(width: width, height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A picture that opens something: no chrome, a little give while it's pressed.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? Motion.press(Motion.pressTile) : 1)
            .animation(Motion.hover, value: configuration.isPressed)
    }
}

/// A card's shape with no content, shown while a feed's first page loads.
struct PlaceholderCard: View {
    let width: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: Space.cardText) {
            Radius.shape(Radius.card).fill(TubeStyle.placeholder).frame(width: width, height: (width * 9 / 16).rounded())
            // The card's text: two title lines across the width, then the avatar and the meta line.
            VStack(alignment: .leading, spacing: Space.s6) {
                Radius.shape(Radius.chip).fill(TubeStyle.placeholder).frame(height: 12)
                Radius.shape(Radius.chip).fill(TubeStyle.placeholder).frame(width: min(160, width * 0.6), height: 12)
                HStack(spacing: Space.s6) {
                    Circle().fill(TubeStyle.placeholder.opacity(0.7)).frame(width: GridMetrics.metaLine, height: GridMetrics.metaLine)
                    Radius.shape(Radius.chip).fill(TubeStyle.placeholder.opacity(0.7)).frame(width: min(110, width * 0.4), height: 10)
                }
            }.frame(width: width, height: GridMetrics.textHeight - Space.cardText, alignment: .topLeading)
        }.frame(width: width).accessibilityHidden(true)
    }
}

/// Placeholder cards at the real size, enough to fill the page, so the grid fills in place instead of jumping in.
/// Nothing shows for the first 150 ms: a feed loading from its cache is there before then, and shouldn't flash.
struct LoadingGrid: View {
    let metrics: GridMetrics
    @Environment(AppModel.self) private var app
    @State private var shown = false
    @State private var pulsing = false

    var body: some View {
        let pitch = metrics.rowHeight + GridMetrics.rowSpacing
        // The detail's height stands in for the viewport's; it's read only while this exists.
        let rows = Int((max(app.detailFrame.height, pitch) / pitch).rounded(.up)) + 1
        VStack(alignment: .leading, spacing: GridMetrics.rowSpacing) {
            if shown {
                ForEach(0..<rows, id: \.self) { _ in
                    HStack(spacing: GridMetrics.spacing) {
                        ForEach(0..<metrics.columns, id: \.self) { column in
                            // A small lag per column, so the pulse drifts across rather than blinking at once.
                            PlaceholderCard(width: metrics.cardWidth)
                                .opacity(pulsing ? 0.55 : 1)
                                .animation(pulsing ? Motion.breathe.repeatForever(autoreverses: true).delay(Double(column) * 0.08) : nil, value: pulsing)
                        }
                    }
                }
                .transition(.opacity)
                // Started once the cards are on screen, so the pulse has a change to animate. Still under Reduce Motion:
                // the shapes alone say it's loading.
                .onAppear { if !Motion.reduced && !app.expandedPlayer { pulsing = true } }
                // Under an open video the feed is faded out: its pulse would run unseen for as long as the page loads.
                .onChange(of: app.expandedPlayer) { _, open in pulsing = !open && !Motion.reduced }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement().accessibilityLabel("Loading videos")
        .task {
            do { try await Task.sleep(for: .milliseconds(Motion.dwellSkeleton)) } catch { return }
            withAnimation(Motion.fade) { shown = true }
        }
    }
}

