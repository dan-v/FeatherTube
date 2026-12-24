import Testing
import TubeCore

@Suite struct VideoChapterTests {
    @Test func videoChapters() {
        let chapters = VideoChapters([(67, "Series preview"), (0, "Intro"), (162, " Neurons "), (67, "Duplicate"), (-1, "Negative"),
                                      (.nan, "NaN"), (900, "Past the end"), (200, "   ")], duration: 600)
        #expect(chapters.chapters.map(\.start) == [0, 67, 162], "Chapters are sorted, deduplicated and bounded by duration")
        #expect(chapters.chapters[2].title == "Neurons", "Chapter titles are trimmed")
        #expect(chapters.index(at: 0) == 0 && chapters.index(at: 66.9) == 0)
        #expect(chapters.index(at: 67) == 1 && chapters.index(at: 161) == 1)
        #expect(chapters.index(at: 162) == 2 && chapters.index(at: 10_000) == 2)
        #expect(chapters.index(at: .infinity) == nil)
        let late = VideoChapters([(10, "First"), (20, "Second")], duration: nil)
        #expect(late.index(at: 5) == nil, "Positions before the first marker have no chapter")
        #expect(VideoChapters([(0, "Only")], duration: 60).isEmpty, "A single chapter is not navigation")
        // Chapter navigation follows YouTube: back restarts the chapter unless it just started.
        #expect(chapters.navigationTarget(from: 30, forward: true) == 67)
        #expect(chapters.navigationTarget(from: 66.9, forward: true) == 162, "A start just ahead isn't a jump")
        #expect(chapters.navigationTarget(from: 170, forward: true) == nil, "Nothing after the last chapter")
        #expect(chapters.navigationTarget(from: 100, forward: false) == 67, "Back restarts the current chapter")
        #expect(chapters.navigationTarget(from: 68, forward: false) == 0, "Back within the grace goes to the previous one")
        #expect(chapters.navigationTarget(from: 1, forward: false) == 0)
        #expect(late.navigationTarget(from: 5, forward: false) == nil && late.navigationTarget(from: 5, forward: true) == 10)
        #expect(VideoChapters([], duration: 60).navigationTarget(from: 5, forward: true) == nil)
    }
}
