import Foundation
import TubeCore

/// Grid density: the smallest card width at each step.
enum CardSize {
    /// The standard size leaves room for "Channel · 366K views · 7 hours ago" on one line: the grid drops a column
    /// rather than cut the channel name short, as youtube.com does.
    static let steps: [Double] = [240, 300, 360, 440]
    static let standard = 300.0
    static func step(_ width: Double, by direction: Int) -> Double {
        let index = steps.firstIndex(of: width) ?? steps.firstIndex(of: standard)!
        return steps[min(steps.count - 1, max(0, index + direction))]
    }
}

/// Column count and exact card size for a width. Rows of known height mean every card's place is known without
/// drawing it, which is what keeps scrolling smooth and the scrollbar from jumping.
struct GridMetrics: Equatable {
    static let spacing: CGFloat = Space.gridColumn
    static let rowSpacing: CGFloat = Space.gridRow
    /// A day header's strip: with the row spacing, 40 pt above its text, and 12 below. The text is framed to `headerLine`
    /// (`feedSection`, 17 pt bold on a 22 pt line, with room), so the strip's height is given rather than whatever the font measures.
    static let headerAbove: CGFloat = Space.s8, headerBelow: CGFloat = Space.s12, headerLine: CGFloat = 24
    static let headerHeight: CGFloat = headerAbove + headerLine + headerBelow
    /// Above the first thing on a page.
    static let topInset: CGFloat = 16
    /// Thumbnail gap (10), then two 17 pt title lines (`cardTitle`), 4, and the 16 pt meta line (avatar and `cardMeta`): 64.
    /// The text runs the card's whole width: no avatar column and no ••• slot beside it.
    static let textHeight: CGFloat = Space.cardText + 2 * 17 + Space.s4 + metaLine
    /// The line under a card's title: as tall as its 16 pt avatar.
    static let metaLine: CGFloat = 16
    let columns: Int
    let cardWidth: CGFloat
    var thumbnailHeight: CGFloat { (cardWidth * 9 / 16).rounded() }
    /// A playlist's numbered list (`GridShape(rowWidth:)`): one video per row, a small picture beside its text, with the row's own padding.
    var table = false
    var rowHeight: CGFloat { table ? GridShape.listRow : thumbnailHeight + Self.textHeight }
    /// Between rows.
    var rowGap: CGFloat { table ? Space.s4 : Self.rowSpacing }
    /// A search result's channel row, at its longest.
    static let listMeasure: CGFloat = 880
    var contentWidth: CGFloat { cardWidth * CGFloat(columns) + Self.spacing * CGFloat(columns - 1) }

    init(tableWidth width: CGFloat) {
        columns = 1
        cardWidth = max(1, width.rounded(.down))
        table = true
    }

    init(width: CGFloat, minimumCard: Double) {
        let available = max(1, width)
        columns = max(1, Int((available + Self.spacing) / (minimumCard + Self.spacing)))
        cardWidth = ((available - Self.spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
    }

    /// Decode sizes, few enough that resizing a window rarely decodes again. Most listings' pictures are 720 wide.
    static let thumbnailSizes = [320, 480, 560, 640, 720]
    /// A thumbnail's pixels for a card, on a Retina screen; a card wider than the source stops at the source.
    static func thumbnailPixels(cardWidth: CGFloat) -> Int { thumbnailSizes.first { CGFloat($0) >= cardWidth * 2 } ?? 720 }
}
