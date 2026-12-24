import Testing
@testable import FeatherTube

@MainActor @Suite struct GridMetricsTests {
    @Test func aWiderPageFitsMoreColumns() {
        #expect(GridMetrics(width: 1200, minimumCard: 300).columns >= 3)
    }
}
