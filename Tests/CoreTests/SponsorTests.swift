import Foundation
import Testing
import TubeCore

@Suite struct SponsorTests {
    @Test func sponsorRanges() {
        let json = """
        [{"segment":[10,20],"category":"sponsor","actionType":"skip","videoDuration":100},
         {"segment":[18,25],"category":"sponsor","actionType":"skip"},
         {"segment":[30,20],"category":"sponsor"},
         {"segment":[-1,4],"category":"sponsor"},
         {"segment":[30,40],"category":"intro"},
         {"segment":[40,50],"category":"sponsor","actionType":"mute"},
         {"segment":[50,60],"category":"sponsor","videoDuration":120},
         {"segment":[80,200],"category":"sponsor"}]
        """
        let segments = try! JSONDecoder().decode([SponsorSegment].self, from: Data(json.utf8))
        #expect(SponsorRanges.skipRanges(segments, duration: 100).map(\.range) == [10.0..<25.0])
        func ranges(_ list: [(String, Double, Double)], duration: Double? = nil, categories: Set<String> = Set(SponsorRanges.allCategories)) -> [Range<Double>] {
            let body = list.map { "{\"segment\":[\($0.1),\($0.2)],\"category\":\"\($0.0)\"}" }.joined(separator: ",")
            return SponsorRanges.skipRanges(try! JSONDecoder().decode([SponsorSegment].self, from: Data("[\(body)]".utf8)), duration: duration, categories: categories).map(\.range)
        }
        // Merging across categories: overlapping, touching, contained and out-of-order segments become one; a gap stays a gap.
        #expect(ranges([("intro", 0, 10), ("sponsor", 5, 20)]) == [0.0..<20.0], "Overlap")
        #expect(ranges([("sponsor", 10, 20), ("selfpromo", 20, 30)]) == [10.0..<30.0], "Touching")
        #expect(ranges([("sponsor", 10, 40), ("intro", 15, 20)]) == [10.0..<40.0], "Contained: the longer end survives")
        #expect(ranges([("outro", 50, 60), ("sponsor", 10, 20), ("preview", 15, 30)]) == [10.0..<30.0, 50.0..<60.0], "Order of arrival doesn't matter")
        #expect(ranges([("sponsor", 10, 20), ("sponsor", 20.01, 30)]) == [10.0..<20.0, 20.01..<30.0], "A real gap stays")
        // A category that's off doesn't bridge two that are on.
        #expect(ranges([("sponsor", 0, 10), ("intro", 10, 20), ("sponsor", 20, 30)], categories: ["sponsor"]) == [0.0..<10.0, 20.0..<30.0])
        #expect(ranges([("sponsor", 0, 10)], categories: []).isEmpty, "Nothing chosen, nothing skipped")
        #expect(ranges([("filler", 0, 10)]).isEmpty, "Unknown categories never skip")
        // The end of the video: one second of slack, an unknown or zero duration doesn't filter.
        #expect(ranges([("sponsor", 90, 101)], duration: 100) == [90.0..<100.0] && ranges([("sponsor", 90, 101.5)], duration: 100).isEmpty)
        #expect(ranges([("sponsor", 90, 500)], duration: nil).count == 1 && ranges([("sponsor", 90, 500)], duration: 0).count == 1)
        // A segment needs exactly a start and an end.
        let shapes = try! JSONDecoder().decode([SponsorSegment].self, from: Data(#"[{"segment":[1],"category":"sponsor"},{"segment":[1,2,3],"category":"sponsor"},{"segment":[],"category":"sponsor"}]"#.utf8))
        #expect(SponsorRanges.skipRanges(shapes, duration: nil).isEmpty)

        func decode(_ json: String) -> [SponsorSegment] { try! JSONDecoder().decode([SponsorSegment].self, from: Data(json.utf8)) }
        let all: Set<String> = ["sponsor", "selfpromo", "interaction", "intro", "outro", "preview"]
        let mixed = decode("""
        [{"segment":[100,110],"category":"intro"},{"segment":[108,130],"category":"sponsor"},{"segment":[120,125],"category":"sponsor"},
         {"segment":[200,210],"category":"outro"},
         {"segment":[300,310],"category":"sponsor"},{"segment":[305,320],"category":"selfpromo"},{"segment":[318,330],"category":"interaction"}]
        """)
        let ranges = SponsorRanges.skipRanges(mixed, duration: 1000, categories: all)
        #expect(ranges.map(\.range) == [100.0..<130.0, 200.0..<210.0, 300.0..<330.0])
        #expect(ranges.map(\.label) == ["intro and sponsor", "end card", "segment"], "merged ranges keep what they hold")
        #expect(SponsorRanges.skipRanges(mixed, duration: 1000, categories: ["sponsor"]).map(\.label) == ["sponsor", "sponsor"])
        // A segment overrunning the end by up to a second ends with the video, so skipping it lands on the end instead of past it.
        let overrun = decode("[{\"segment\":[901,908],\"category\":\"outro\"}]")
        #expect(SponsorRanges.skipRanges(overrun, duration: 907.5, categories: all).map(\.range) == [901.0..<907.5])
    }
}
