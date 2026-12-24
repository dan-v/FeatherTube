import CoreGraphics
import Testing
@testable import TubeCore

/// Three columns of 100 × 80 cells, 20 between columns, 10 between rows, 40 pt headers, 16 above, 24 beside.
@Suite struct GridLayoutTests {
    let metrics = GridLayout.Metrics(columns: 3, cell: CGSize(width: 100, height: 80), columnGap: 20, rowGap: 10, header: 40, top: 16, left: 24)
    /// Rows of 3 + 2, then 1, then 3 + 3 + 1.
    var layout: GridLayout { GridLayout(metrics: metrics, sectionCounts: [5, 1, 7]) }

    // MARK: Places

    @Test func framesFollowSectionsRowsAndColumns() {
        #expect(layout.frame(0) == CGRect(x: 24, y: 56, width: 100, height: 80))
        #expect(layout.frame(2).minX == 264)
        #expect(layout.frame(3) == CGRect(x: 24, y: 146, width: 100, height: 80))
        // The second section starts after two rows: 16 + 40 + 2 × 90, then its own header.
        #expect(layout.headerTop(1) == 236)
        #expect(layout.frame(5).minY == 276)
        #expect(layout.count == 13)
        #expect(layout.height == layout.frame(12).maxY)
    }

    @Test func emptySectionsTakeNoRoom() {
        let gaps = GridLayout(metrics: metrics, sectionCounts: [0, 5, 0, 1, 7, 0])
        #expect(gaps == layout)
        #expect(gaps.sections.count == 3)
    }

    @Test func anEmptyPageHasNoItems() {
        let empty = GridLayout(metrics: metrics, sectionCounts: [])
        #expect(empty.height == 16)
        #expect(empty.items(from: 0, to: 1000).isEmpty)
        #expect(empty.item(at: CGPoint(x: 30, y: 60)) == nil)
        #expect(empty.move(.down, from: nil) == nil)
        #expect(empty.start(at: 500) == nil && empty.move(.down, from: 3, in: 0...100) == nil)
        #expect(empty.pinnedHeader(at: 500) == nil)
    }

    // MARK: What's in view

    @Test func aStripHoldsEveryRowItTouches() {
        #expect(layout.items(from: 0, to: 60) == 0..<3)
        #expect(layout.items(from: 100, to: 150) == 0..<5)
        #expect(layout.items(from: 140, to: 230) == 3..<5)   // the gap under the first row isn't the row
        #expect(layout.items(from: 230, to: 270).isEmpty)    // only the second header
        #expect(layout.items(from: -500, to: 5000) == 0..<13)
        #expect(layout.items(from: 5000, to: 6000).isEmpty)
    }

    /// The fast answer against the obvious one, over many shapes of page.
    @Test(arguments: [1, 2, 3, 5]) func stripsAgreeWithEveryFrame(columns: Int) {
        var metrics = metrics; metrics.columns = columns
        for counts in [[1], [3, 4], [5, 1, 7], [2, 9, 1, 1, 30]] {
            let layout = GridLayout(metrics: metrics, sectionCounts: counts)
            for top in stride(from: CGFloat(-40), to: layout.height + 60, by: 7) {
                let strip = top..<top + 95
                let touching = (0..<layout.count).filter { layout.frame($0).maxY > strip.lowerBound && layout.frame($0).minY < strip.upperBound }
                #expect(Array(layout.items(from: strip.lowerBound, to: strip.upperBound)) == touching, "columns \(columns), \(counts), from \(top)")
            }
        }
    }

    @Test func pointsFindTheirItemAndGapsFindNone() {
        for item in 0..<layout.count {
            let frame = layout.frame(item)
            #expect(layout.item(at: CGPoint(x: frame.midX, y: frame.midY)) == item)
            #expect(layout.item(at: CGPoint(x: frame.maxX + 5, y: frame.midY)) == nil)
            #expect(layout.item(at: CGPoint(x: frame.midX, y: frame.maxY + 5)) == nil)
        }
        #expect(layout.item(at: CGPoint(x: 30, y: 30)) == nil)     // the first header
        #expect(layout.item(at: CGPoint(x: 10, y: 60)) == nil)     // the page's margin
        #expect(layout.item(at: CGPoint(x: 270, y: 150)) == nil)   // the short row's empty end
        #expect(layout.item(at: CGPoint(x: CGFloat.nan, y: 60)) == nil)
    }

    // MARK: The pinned header

    @Test func theNextHeaderPushesThePinnedOneOut() throws {
        #expect(layout.pinnedHeader(at: 0) == nil)
        let held = try #require(layout.pinnedHeader(at: 100))
        #expect(held.section == 0 && held.y == 100)
        let pushed = try #require(layout.pinnedHeader(at: 210))   // the next starts at 236, 26 below
        #expect(pushed.section == 0 && pushed.y == 196)
        let next = try #require(layout.pinnedHeader(at: 236))
        #expect(next.section == 1 && next.y == 236)
        #expect(layout.pinnedHeader(at: 9000)?.section == 2)
    }

    @Test func pagesWithoutHeadersPinNothing() {
        var metrics = metrics; metrics.header = 0
        #expect(GridLayout(metrics: metrics, sectionCounts: [9]).pinnedHeader(at: 200) == nil)
    }

    // MARK: Arrow keys

    @Test func anyKeyStartsAtTheFirstItem() {
        for direction in [GridLayout.Direction.left, .right, .up, .down] {
            #expect(layout.move(direction, from: nil) == 0)
            #expect(layout.move(direction, from: 99) == 0)
        }
    }

    @Test func leftAndRightReadOn() {
        #expect(layout.move(.right, from: 2) == 3)
        #expect(layout.move(.right, from: 4) == 5)
        #expect(layout.move(.left, from: 5) == 4)
        #expect(layout.move(.left, from: 0) == 0)
        #expect(layout.move(.right, from: 12) == 12)
    }

    @Test func upAndDownKeepTheColumn() {
        #expect(layout.move(.down, from: 1) == 4)
        #expect(layout.move(.down, from: 2) == 4)     // a shorter row: its last
        #expect(layout.move(.down, from: 4) == 5)     // the next section has one
        #expect(layout.move(.down, from: 5) == 6)
        #expect(layout.move(.up, from: 8) == 5)
        #expect(layout.move(.up, from: 5) == 3)
        #expect(layout.move(.up, from: 1) == 1)
        #expect(layout.move(.down, from: 12) == 12)
    }

    /// The first rows are at 56, 146 and 276, and a heading 40 high stays over the top one.
    @Test func withNothingInSightTheyStartAtTheFirstWholeRow() {
        #expect(layout.start(at: -300) == 0 && layout.start(at: 0) == 0 && layout.start(at: 16) == 0)
        #expect(layout.start(at: 17) == 3, "the heading is over the first row's top")
        #expect(layout.start(at: 106) == 3 && layout.start(at: 107) == 5)
        #expect(layout.start(at: 9000) == 12, "past the end, the last row")
    }

    @Test func anItemOutOfViewIsntWhereYouAre() {
        let view: ClosedRange<CGFloat> = 150...450   // from the second row, half under the heading, to the last section's first
        #expect((0..<layout.count).filter { layout.shows($0, in: view) } == Array(3..<9))
        #expect(layout.move(.right, from: 4, in: view) == 5 && layout.move(.up, from: 3, in: view) == 0)
        for gone in [nil, 1, 10, 99] { #expect(layout.move(.up, from: gone, in: view) == 5) }
    }

    @Test func revealingScrollsAsLittleAsItCan() {
        #expect(layout.offset(revealing: 0, in: 0...400) == nil)
        #expect(layout.offset(revealing: 3, in: 0...200) == 26)      // its bottom, 226, comes to the view's
        #expect(layout.offset(revealing: 0, in: 100...300) == 16)    // clear of the pinned header
        #expect(layout.offset(revealing: 99, in: 0...10) == nil)
    }
}
