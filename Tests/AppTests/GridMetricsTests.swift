import Foundation
import Testing
@testable import FeatherTube

/// How many cards go side by side, and how wide they are.
@MainActor @Suite struct GridMetricsTests {
    /// No narrower than was asked for unless there's room for only one, never past the page's edge, and no room left for one more.
    @Test(arguments: CardSize.steps) func asManyCardsAsFitFillThePage(_ smallest: Double) {
        let wrong = stride(from: 100, through: 4000, by: 0.5).filter { (width: CGFloat) in
            let grid = GridMetrics(width: width, minimumCard: smallest), spare = width - grid.contentWidth
            let withOneMore = CGFloat(grid.columns + 1) * smallest + CGFloat(grid.columns) * GridMetrics.spacing
            return grid.columns > 1 && grid.cardWidth < smallest || spare < 0 || spare >= CGFloat(grid.columns) || withOneMore <= width
        }
        #expect(wrong.isEmpty)
    }

    @Test func aPageWithNoWidthYetHasOneColumn() {
        for grid in [GridMetrics(width: -40, minimumCard: 300), GridMetrics(width: 0, minimumCard: 300), GridMetrics(tableWidth: 0)] {
            #expect(grid.columns == 1 && grid.cardWidth == 1)
        }
    }

    @Test func theCardSizeStopsAtItsEnds() {
        #expect(CardSize.step(300, by: 1) == 360 && CardSize.step(440, by: 1) == 440 && CardSize.step(240, by: -1) == 240)
        #expect(CardSize.step(317, by: -1) == 240, "one that's no longer a step counts as the standard one")
    }
}
