import AppKit
import TubeCore
@testable import FeatherTube

/// The app's own grid, 300 videos in a window that's never shown, scrolled a frame at a time. It counts what each frame costs the app:
/// layers moved, rows filled, words drawn. What the window server then does with them only shows on screen (`scripts/yt bench scroll`).
@MainActor final class ScrollBench {
    /// As far as a fast flick goes between two frames of a 120 Hz screen (1,800 points a second), for forty rows.
    static let step: CGFloat = 15, rows: CGFloat = 40
    private let scroll = NSScrollView(), window: NSWindow, grid: GridView
    private static let picture: CGImage = {
        let context = CGContext(data: nil, width: 640, height: 360, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        return context.makeImage()!
    }()

    static func measureAll(_ videos: [FeedVideo]) {
        let feed = content(videos), page = ScrollBench(feed)
        // Rows nobody has seen: their words are drawn, on whichever thread gets there first. It includes opening the page.
        measure("scroll_40_rows_new", minimum: 5) { ScrollBench(feed).pass() } right: { $0 > 0 }
        measure("scroll_40_rows_again", minimum: 5) { page.pass() } right: { $0 > 0 }
        measure("feed_grid_refresh") { page.refresh(feed) } right: { $0 >= 12 }
    }

    static func content(_ videos: [FeedVideo]) -> GridContent {
        let days = stride(from: 0, to: videos.count, by: 50).map { GridContent.Section(title: "Day \($0 / 50)", videos: Array(videos[$0..<min(videos.count, $0 + 50)])) }
        return GridContent(sections: days, card: {
            GridCard(video: $0, words: CardWords(title: $0.title, channel: $0.channelTitle, facts: ["12K views", "3 days ago"]), avatar: $0.avatarURL)
        }, shape: GridShape(cardWidth: 320), columns: 4)
    }

    init(_ content: GridContent) {
        // Every picture is there already: decoding is another thread's work, and the network isn't this program's to use.
        grid = GridView(drawings: CardDrawings(), pictures: GridPictures(cached: { _, _ in Self.picture }, load: { _, _, _ in nil }, prefetch: { _, _ in }))
        let size = CGSize(width: 1400, height: 900)
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        scroll.frame = CGRect(origin: .zero, size: size)
        grid.frame = CGRect(x: 0, y: 0, width: size.width, height: GridView.layout(content).height)
        scroll.documentView = grid
        window.contentView = scroll
        grid.show(content)
        CATransaction.flush()
    }

    /// Down forty rows from the top. The number of frames.
    func pass() -> Int {
        let row = grid.layoutMap.metrics.cell.height + grid.layoutMap.metrics.rowGap, frames = Int(Self.rows * row / Self.step)
        for frame in 0...frames {
            scroll.contentView.scroll(to: CGPoint(x: 0, y: CGFloat(frame) * Self.step))
            CATransaction.flush()
        }
        // Where it stopped is what's there, with its words: a grid that stood still, or drew nothing, would be the quickest of all.
        require((12...28).contains(grid.cells.count), "\(grid.cells.count) cells for a screen of cards")
        require(grid.cells.keys.contains(Int(Self.rows) * 4 + 4) && !grid.cells.keys.contains(0), "It didn't scroll")
        require(grid.cells.values.allSatisfy { $0.drawn != nil }, "Cards without their words")
        return frames
    }

    /// The same content again, as when one watched marker changed.
    func refresh(_ content: GridContent) -> Int { grid.show(content); CATransaction.flush(); return grid.cells.count }
}
