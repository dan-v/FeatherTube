import Foundation
import Testing
import TubeCore

@Suite struct WatchMarkTests {
    @Test func watchMarks() {
        let chapter: (String, Int) -> [String: Any] = { title, ms in ["chapterRenderer": ["title": ["simpleText": title], "timeRangeStartMillis": ms]] }
        let response: [String: Any] = [
            "playerOverlays": ["playerOverlayRenderer": ["decoratedPlayerBarRenderer": ["decoratedPlayerBarRenderer": ["playerBar": ["multiMarkersPlayerBarRenderer": ["markersMap": [
                ["key": "HEATSEEKER", "value": [:]],
                ["key": "AUTO_CHAPTERS", "value": ["chapters": [chapter("Automatic", 0)]]],
                ["key": "DESCRIPTION_CHAPTERS", "value": ["chapters": [chapter("Intro", 0), chapter("Main", 90_500)]]],
            ]]]]]]],
            "frameworkUpdates": ["entityBatchUpdate": ["mutations": [
                ["payload": ["macroMarkersListEntity": ["markersList": ["markerType": "MARKER_TYPE_TIMESTAMPS", "markers": [["startMillis": "0", "durationMillis": "1", "intensityScoreNormalized": 1]]]]]],
                ["payload": ["macroMarkersListEntity": ["markersList": ["markerType": "MARKER_TYPE_HEATMAP", "markers": [
                    ["startMillis": "0", "durationMillis": "2000", "intensityScoreNormalized": 1],
                    ["startMillis": "2000", "durationMillis": "2000", "intensityScoreNormalized": 0.25],
                    ["startMillis": "bad"],
                ]]]]],
            ]]],
            "contents": ["twoColumnWatchNextResults": ["results": ["results": ["contents": [
                ["videoPrimaryInfoRenderer": [:]],
                ["videoSecondaryInfoRenderer": ["owner": ["videoOwnerRenderer": ["title": ["runs": [["text": "A "], ["text": "Channel"]]]]]]],
            ]]]]],
        ]
        let marks = WatchMarks.parse(inWatchNext: response)
        #expect(marks.chapters == [.init(start: 0, title: "Intro"), .init(start: 90.5, title: "Main")], "The creator's chapters win over automatic ones")
        #expect(marks.heat.count == 2 && marks.heat[1].start == 2 && marks.heat[1].end == 4 && marks.heat[1].value == 0.25, "Only the heatmap's markers, and a bad one is dropped")
        #expect(marks.channelTitle == "A Channel")
        #expect(WatchMarks.parse(inWatchNext: [:]) == WatchMarks(), "An unknown layout is nothing, not a failure")

        let panel: [String: Any] = ["engagementPanels": [
            ["engagementPanelSectionListRenderer": ["panelIdentifier": "other"]],
            ["engagementPanelSectionListRenderer": ["panelIdentifier": "engagement-panel-macro-markers-description-chapters", "content": ["macroMarkersListRenderer": ["contents": [
                ["macroMarkersListItemRenderer": ["timeDescription": ["simpleText": "0:00"], "title": ["simpleText": "One"]]],
                ["macroMarkersListItemRenderer": ["timeDescription": ["simpleText": "1:02:03"], "title": ["simpleText": "Two"]]],
            ]]]]],
        ]]
        #expect(WatchMarks.parse(inWatchNext: panel).chapters == [.init(start: 0, title: "One"), .init(start: 3723, title: "Two")], "The chapter panel, when the player bar has none")

        let leading = WatchMarks.chapters(inDescription: "Thanks for watching!\n\n0:00 Intro\n1:30 - The middle\n(12:05) The end\nhttps://example.com/1:30\n")
        #expect(leading == [.init(start: 0, title: "Intro"), .init(start: 90, title: "The middle"), .init(start: 725, title: "The end")])
        let trailing = WatchMarks.chapters(inDescription: "Intro - 00:00\nMiddle: 05:00\nEnd 1:00:00")
        #expect(trailing.map(\.start) == [0, 300, 3600] && trailing[1].title == "Middle")
        #expect(WatchMarks.chapters(inDescription: "1:00 Late\n2:00 Start\n3:00 Here").isEmpty, "Chapters start at zero")
        #expect(WatchMarks.chapters(inDescription: "0:00 Only\n2:00 Two").isEmpty, "Fewer than three aren't chapters")
        #expect(WatchMarks.chapters(inDescription: "Meet at 10:30 tomorrow\nOr 11:45 maybe\nNot 12:00 then").isEmpty, "A time mid-sentence isn't a chapter")
        #expect(WatchMarks.chapters(inDescription: "0:00 A\n0:99 B\n1:61 C\n2:00 D\n3:00 E").map(\.title) == ["A", "D", "E"], "Out-of-range times are ignored")
    }
}
