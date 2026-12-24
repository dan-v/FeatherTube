import Foundation
import Testing
import TubeCore

@Suite struct StoryboardTests {
    @Test func storyboard() {
        let sheet = { (n: Int, duration: Double) in Storyboard.Sheet(url: URL(string: "https://i.ytimg.com/sb/x/storyboard3_L3/M\(n).jpg")!, duration: duration) }
        // 3×3 frames per sheet, one frame every 10 s: sheets cover 90 s each, the last is shorter.
        let board = Storyboard(sheets: [sheet(0, 90), sheet(1, 90), sheet(2, 25)], columns: 3, rows: 3, fps: 0.1)!
        #expect(board.tile(at: 0) == .init(sheet: board.sheets[0].url, column: 0, row: 0))
        #expect(board.tile(at: 45) == .init(sheet: board.sheets[0].url, column: 1, row: 1), "Frame 4 of a 3×3 sheet is the centre")
        #expect(board.tile(at: 95) == .init(sheet: board.sheets[1].url, column: 0, row: 0), "Sheets are found by their durations")
        #expect(board.tile(at: 89.9)?.column == 2 && board.tile(at: 89.9)?.row == 2)
        #expect(board.tile(at: 10_000)?.sheet == board.sheets[2].url, "Past the end stays on the last sheet")
        #expect(Storyboard(sheets: [Storyboard.Sheet(url: URL(string: "https://example.com/M0.jpg")!, duration: 90)], columns: 3, rows: 3, fps: 0.1) == nil,
                     "Only YouTube's image host")
        #expect(Storyboard(sheets: [sheet(0, 90)], columns: 0, rows: 3, fps: 0.1) == nil && Storyboard(sheets: [], columns: 3, rows: 3, fps: 0.1) == nil)

        let heat = Heatmap([.init(start: 10, end: 20, value: 0.2), .init(start: 0, end: 10, value: 0.5), .init(start: 20, end: 40, value: .nan)], duration: 30)!
        #expect(heat.segments.map(\.start) == [0, 10] && heat.segments.map(\.value) == [1, 0.4], "Sorted, invalid dropped, peak scaled to 1")
        #expect(Heatmap([.init(start: 0, end: 10, value: 0)], duration: 10) == nil, "Nothing to draw")
    }
}
