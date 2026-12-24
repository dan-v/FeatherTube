import Foundation
import Testing
@testable import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// When the watch page asks for what around a video, with YouTube's answers given here and no player.
@MainActor @Suite struct WatchDetailsTests {
    let related = Answer<[RelatedVideo]>(), marks = Answer<WatchMarks?>(), boards = Answer<Storyboard?>()
    let known = Known(), details: WatchDetails
    let video = FeedVideo.sample(1).id, other = FeedVideo.sample(2).id
    let suggestion = RelatedVideo(video: .sample(9), facts: "")
    let sharp = Storyboard(sheets: [.init(url: URL(string: "https://i.ytimg.com/sb/1.jpg")!, duration: 60)], columns: 5, rows: 5, fps: 1)
    let chapters = WatchMarks(chapters: [.init(start: 0, title: "One"), .init(start: 20, title: "Two")], channelTitle: "Its channel")

    final class Known { var marks: [String: WatchMarks] = [:] }

    init() {
        details = WatchDetails(.init(related: { [related] _ in try await related() }, marks: { [marks] _ in try? await marks() ?? nil },
                                     knownMarks: { [known] in known.marks[$0] }, storyboard: { [boards] _ in try? await boards() ?? nil }))
    }

    func open(_ id: String, lean: Bool = false, inProcess: Bool = false, sameVideo: Bool = false) {
        var stream = FeatherTube.Stream.minute()
        stream.lean = lean; stream.answeredInProcess = inProcess
        details.opened(id, stream, info: WatchInfo(stream, listedAt: nil), sameVideo: sameVideo)
    }
    /// Anything asked for has been by now.
    func settle() async { try? await Task.sleep(for: .milliseconds(20)) }

    @Test func suggestionsWaitForThePictureAndThePage() async {
        open(video)
        details.visible = true
        await settle()
        #expect(related.asked == 0 && !details.related.loaded, "nothing competes with the start")
        details.visible = false
        details.firstFrame()
        await settle()
        #expect(related.asked == 0, "watched in the Floating Player")
        details.visible = true
        await until({ related.isWaiting }); related.give([suggestion])
        await until({ details.related.videos == [suggestion] })
        details.visible = false; details.visible = true; details.firstFrame()
        await settle()
        #expect(related.asked == 1, "asked once")
    }

    @Test func aSwitchKeepsThemAndAnotherVideoDoesnt() async {
        details.visible = true
        open(video); details.firstFrame()
        await until({ related.isWaiting })
        open(video, sameVideo: true)
        related.give([suggestion])
        await until({ details.related.videos == [suggestion] }, "an answer on its way is still this video's")
        open(video, sameVideo: true); details.firstFrame()
        #expect(details.related.videos == [suggestion] && related.asked == 1)
        open(other)
        #expect(details.related == .finding)
    }

    @Test func aSwitchBeforeTheyWereAskedForStillAsks() async {
        details.visible = true
        open(video)
        open(video, sameVideo: true); details.firstFrame()
        await until({ related.isWaiting }); related.give([])
        await until({ details.related.loaded })
    }

    @Test func aLateAnswerIsNotAnotherVideos() async {
        details.visible = true
        open(video, lean: true, inProcess: true); details.firstFrame()
        await until({ related.isWaiting && marks.isWaiting && boards.isWaiting })
        open(other)
        related.give([suggestion]); marks.give(chapters); boards.give(sharp)
        await settle()
        #expect(details.related == .finding && details.info?.chapters.isEmpty == true && details.info?.storyboard == nil)
    }

    @Test func tryAgainAsksAgain() async {
        details.visible = true
        open(video); details.firstFrame()
        await until({ related.isWaiting }); related.fail()
        await until({ details.related == .failed })
        details.retryRelated()
        #expect(details.related == .finding)
        await until({ related.isWaiting }); related.give([suggestion])
        await until({ details.related.videos == [suggestion] })
        details.retryRelated()
        await settle()
        #expect(related.asked == 2, "only what failed")
    }

    @Test func aLeanStreamGetsItsMarksAfterThePicture() async {
        var named: [String] = []
        details.channelNamed = { id, title in named += [id, title] }
        open(video, lean: true)
        await settle()
        #expect(marks.asked == 0 && details.info != nil)
        details.firstFrame()
        await until({ marks.isWaiting }); marks.give(chapters)
        await until({ details.info?.chapters.chapters.map(\.title) == ["One", "Two"] })
        #expect(named == [video, "Its channel"] && boards.asked == 0)
        // Known from then on: there at once after a switch, with nothing asked.
        known.marks[video] = chapters
        open(video, lean: true, sameVideo: true)
        #expect(details.info?.chapters.isEmpty == false)
        details.firstFrame()
        await settle()
        #expect(marks.asked == 1)
    }

    @Test func aStreamWithEverythingAsksForNothing() async {
        open(video); details.firstFrame()
        await settle()
        #expect(marks.asked == 0 && boards.asked == 0)
    }

    @Test func smallPreviewsAreReplacedBySharperOnes() async {
        open(video, inProcess: true); details.firstFrame()
        await until({ boards.isWaiting }); boards.give(nil)
        await settle()
        #expect(details.info?.storyboard == nil, "signed out there are none")
        details.firstFrame()
        await until({ boards.isWaiting }); boards.give(sharp)
        await until({ details.info?.storyboard == sharp })
        details.firstFrame()   // back from the Floating Player
        await settle()
        #expect(boards.asked == 2, "it has them")
    }

    @Test func lettingGoLeavesNothingToAsk() async {
        details.visible = true
        open(video, lean: true); details.firstFrame()
        await until({ related.isWaiting && marks.isWaiting })
        related.give([suggestion])
        await until({ details.related.loaded })
        details.released()
        marks.give(chapters)
        await settle()
        #expect(details.info == nil && details.related == .found([]), "its list goes; that it was read stays until the next video")
        details.firstFrame()
        await settle()
        #expect(related.asked == 1 && marks.asked == 1)
    }
}
