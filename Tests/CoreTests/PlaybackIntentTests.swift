import Testing
import TubeCore

@Suite struct PlaybackIntentTests {
    @Test func playbackIntent() {
        var intent = PlaybackIntent()
        #expect(!intent.wantsPlayback)
        let firstSeek = intent.request(true)
        #expect(intent.allowsResume(after: firstSeek))
        intent.request(false)
        #expect(!intent.allowsResume(after: firstSeek), "Pausing must cancel asynchronous autoplay")
        let secondSeek = intent.request(true)
        #expect(!intent.allowsResume(after: firstSeek), "Play again must not revive an older seek")
        #expect(intent.allowsResume(after: secondSeek))
        let replacement = intent.request(true)
        #expect(!intent.allowsResume(after: secondSeek), "Selecting another video invalidates the prior video's completion")
        #expect(intent.allowsResume(after: replacement))
        intent.request(false)
        #expect(!intent.allowsResume(after: replacement), "Stop must invalidate pending autoplay")

        let pending = intent.requestSelection(keepingCurrentPlayback: true)
        #expect(!intent.wantsPlayback, "Selecting a replacement must not start the paused old video")
        intent.acceptSelection(requestedAt: pending)
        #expect(intent.wantsPlayback, "The replacement autoplays once it is ready")
        let nextPending = intent.requestSelection(keepingCurrentPlayback: true)
        intent.request(false)
        intent.acceptSelection(requestedAt: nextPending)
        #expect(!intent.wantsPlayback, "Pausing during resolution must also pause the replacement")
        let firstSelection = intent.requestSelection(keepingCurrentPlayback: false)
        #expect(intent.wantsPlayback && intent.allowsResume(after: firstSelection))

    }
}
