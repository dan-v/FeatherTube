import Foundation
import Testing
import TubeCore

/// Trimmed from real responses for prefix 0000: two videos sharing it, the second with both kinds, gaps and a skip.
private let response = #"""
[{"videoID":"AAAAAAAAAAA","segments":[{"category":"sponsor","actionType":"skip","segment":[5,9],"UUID":"a1","videoDuration":100,"locked":0,"votes":3,"description":""}],"hash":"0000aa"},
{"videoID":"w9J7BrLx0yY","hash":"0000bb","segments":[
{"category":"chapter","actionType":"chapter","segment":[104.001,406.508],"UUID":"c1","videoDuration":1277.661,"locked":0,"votes":0,"description":"Kaiya"},
{"category":"poi_highlight","actionType":"poi","segment":[425.607,425.607],"UUID":"c2","videoDuration":1277.661,"locked":0,"votes":0,"description":""},
{"category":"chapter","actionType":"chapter","segment":[425.607,547.221],"UUID":"c3","videoDuration":1277.661,"locked":0,"votes":0,"description":"Cg5- Sparkly Abs"},
{"category":"chapter","actionType":"chapter","segment":[553.315,689.493],"UUID":"c4","videoDuration":1277.661,"locked":0,"votes":0,"description":"Cg5 - Why the chicken croos the road?"},
{"category":"sponsor","actionType":"skip","segment":[10,20],"UUID":"c5","videoDuration":1277.661,"locked":0,"votes":1,"description":""},
{"category":"chapter","actionType":"chapter","segment":"not a range","UUID":"c6","description":"Bad"}]}]
"""#

private func segment(_ category: String, _ action: String, _ start: Double, _ end: Double, _ title: String = "", submitted: Double? = nil) -> SponsorSegment {
    var object: [String: Any] = ["category": category, "actionType": action, "segment": [start, end], "description": title]
    if let submitted { object["videoDuration"] = submitted }
    return try! JSONDecoder().decode(SponsorSegment.self, from: JSONSerialization.data(withJSONObject: object))
}

private extension CommunityMarks {
    init(chaptersOf chapters: VideoChapters) {
        self.init(chapters.chapters.enumerated().map { index, chapter in
            segment("chapter", "chapter", chapter.start, chapters.chapters.indices.contains(index + 1) ? chapters.chapters[index + 1].start : 100, chapter.title)
        }, duration: 100)
    }
}

@Suite struct CommunityMarkTests {
    @Test func communityMarks() {
        // The real shape.
        let real = try! SponsorRanges.segments(in: Data(response.utf8), videoID: "w9J7BrLx0yY")
        #expect(real.count == 5, "only this video's, and a malformed segment costs only itself")
        #expect(try! SponsorRanges.segments(in: Data(response.utf8), videoID: "BBBBBBBBBBB").isEmpty)
        let marks = CommunityMarks(real, duration: 1277.661)
        #expect(marks.highlight == 425.607)
        #expect(marks.chapters.chapters.map(\.title) == ["Kaiya", "Cg5- Sparkly Abs", "Cg5 - Why the chicken croos the road?"])
        #expect(marks.chapters.index(at: 50) == nil, "before the first")
        #expect(marks.chapters.index(at: 200) == 0 && marks.chapters.index(at: 410) == nil, "a gap has no title")
        #expect(marks.chapters.index(at: 1000) == nil, "nor does what follows the last")
        #expect(marks.chapters.boundaries == [104.001, 406.508, 425.607, 547.221, 553.315, 689.493])

        // Never skips: not under any setting, not as a skip action, and the lookup keeps its skip categories apart.
        let kinds = Set(SponsorRanges.allCategories)
        #expect(SponsorRanges.skipRanges(real, duration: 1277.661, categories: kinds).map(\.range) == [10.0..<20.0])
        let dressedUp = [segment("chapter", "skip", 1, 2, "A"), segment("poi_highlight", "skip", 3, 4), segment("chapter", "chapter", 5, 6, "B"), segment("poi_highlight", "poi", 7, 7)]
        #expect(SponsorRanges.skipRanges(dressedUp, duration: 100, categories: kinds.union(["chapter", "poi_highlight"])).isEmpty)
        #expect(!kinds.contains("chapter") && !kinds.contains("poi_highlight") && !kinds.contains("filler"))
        #expect(SponsorRanges.lookupQuery.contains("category=chapter") && SponsorRanges.lookupQuery.contains("category=poi_highlight") && !SponsorRanges.lookupQuery.contains("filler"))
        #expect(SponsorRanges.lookupQuery.contains("actionType=skip") && !SponsorRanges.lookupQuery.contains("videoID"))
        #expect(CommunityMarks([segment("chapter", "skip", 1, 2, "A"), segment("chapter", "skip", 5, 6, "B"), segment("poi_highlight", "skip", 3, 3), segment("sponsor", "chapter", 7, 8, "C")], duration: 100) == .none, "the kind and its action must agree")
        let oddTitle = try! JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"sponsor","segment":[1,2],"description":5}"#.utf8))
        #expect(oddTitle.description == nil && SponsorRanges.skipRanges([oddTitle], duration: nil).count == 1, "an odd title doesn't cost a skip")

        // Selection.
        func flat(_ list: [(Double, Double, String)], duration: Double = 1000) -> VideoChapters { CommunityMarks(list.map { segment("chapter", "chapter", $0.0, $0.1, $0.2) }, duration: duration).chapters }
        let own = VideoChapters([(0, "Theirs"), (10, "Too")], duration: 100), community = flat([(0, 50, "Ours"), (50, 100, "More")], duration: 100)
        #expect(CommunityMarks(chaptersOf: community).chapters(preferring: own) == own, "YouTube's win")
        #expect(CommunityMarks(chaptersOf: community).chapters(preferring: VideoChapters([], duration: 100)) == community)
        #expect(CommunityMarks(chaptersOf: community).chapters(preferring: nil) == community)
        #expect(community.chapters.allSatisfy { $0.end == nil }, "contiguous chapters reaching the end have no ends to keep")
        #expect(flat([(0, 50, "Only")]).isEmpty, "the existing rule: one chapter is not navigation")
        #expect(flat([(0, 50, "  "), (50, 60, "A")]).isEmpty, "an empty title is dropped")
        let nested = flat([(0, 100, "Start"), (100, 900, "Sonic"), (100, 300, "Act 1"), (300, 500, "Act 2"), (900, 1000, "End")])
        #expect(nested.chapters.map(\.title) == ["Start", "Act 1", "Act 2", "Sonic", "End"], "the innermost holds each stretch, and the outer resumes")
        #expect(nested.chapters.map(\.start) == [0, 100, 300, 500, 900])
        let slips = flat([(6.6, 22.948, "Intro"), (22.957, 345.679, "One"), (345.669, 508.4, "Two")], duration: 509)
        #expect(slips.chapters.map(\.title) == ["Intro", "One", "Two"] && slips.boundaries.count == 3, "real rounding between chapters adds neither a chapter nor a gap: \(slips.chapters)")

        // Bad values.
        func highlight(_ start: Double, _ end: Double, submitted: Double? = nil, duration: Double? = 100) -> Double? { CommunityMarks([segment("poi_highlight", "poi", start, end, submitted: submitted)], duration: duration).highlight }
        #expect(highlight(50, 50) == 50 && highlight(0, 0) == 0)
        #expect(highlight(50, 50, submitted: 101) == 50 && highlight(50, 50, submitted: 110) == nil, "from another cut of the video")
        for (start, end) in [(100.0, 100.0), (99.5, 99.5), (500, 500), (1e300, 1e300), (-1, -1), (50, 40)] {
            #expect(highlight(start, end) == nil, "\(start)")
        }
        #expect(highlight(50, 50, duration: nil) == nil && highlight(50, 50, duration: 0) == nil && highlight(50, 50, duration: .nan) == nil && highlight(50, 50, duration: 1e300) == 50)
        let short = try! JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"poi_highlight","actionType":"poi","segment":[5]}"#.utf8))
        #expect(CommunityMarks([short], duration: 100).highlight == nil)
        #expect(flat([(1e300, 2e300, "A"), (-5, 5, "B"), (500, 5000, "C"), (5, 5, "D"), (7, 3, "E")]).isEmpty)
        #expect((try? JSONDecoder().decode(SponsorSegment.self, from: Data(#"{"category":"poi_highlight","actionType":"poi","segment":[1e999,1e999]}"#.utf8))) == nil, "JSON can't carry an infinity past the decoder")
        #expect(flat([(1e300, 1e301, "A"), (20, 30, "C"), (30, 40, "D")], duration: 50).chapters.map(\.title) == ["C", "D"])
        let many = (0..<5000).map { (Double($0) * 2, Double($0) * 2 + 2, "C\($0)") }
        #expect(flat(many, duration: 10_000).chapters.count == 300, "bounded, however many arrive")
        #expect(CommunityMarks([], duration: 100) == CommunityMarks([], duration: nil), "nothing is nothing")
    }
}
