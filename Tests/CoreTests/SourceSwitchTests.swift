import Testing
import TubeCore

@Suite struct SourceSwitchTests {
    /// A switch of the stream under the video playing (`SourceSwitch`): prepare, adopt, hold, settle, and every way one ends early.
    @Test func sourceSwitch() {
        /// What the quality pill shows (TransportControls): a spinner while a switch prepares or holds.
        func spinner(_ s: SourceSwitch) -> Bool { s.preparing || s.holding }

        // Prepare → adopt → hold → settle, for a quality switch.
        var s = SourceSwitch()
        s.wanted.quality = 720
        s.open(switching: true)
        #expect(s.preparing && !s.holding && spinner(s) && s.installed.quality == nil, "Preparing: the old stream plays on")
        s.adopt(switching: true)
        s.install(listening: false)
        #expect(!s.preparing && s.holding && spinner(s) && s.installed.quality == 720, "In, under the held frame")
        #expect(!s.covered, "Nothing covers it until a still is up")
        s.cover(false)
        #expect(s.holding && !s.covered, "No picture to hold: it still settles by the same rule")
        s.cover(true)
        #expect(s.covered)
        #expect(!s.settle(hasFirstFrame: false, seeking: false, itemFailed: false) && s.holding, "No first frame yet")
        #expect(!s.settle(hasFirstFrame: true, seeking: true, itemFailed: false) && s.holding, "Still seeking to where the old one was")
        #expect(s.settle(hasFirstFrame: true, seeking: false, itemFailed: false) && !s.holding && !s.covered && !spinner(s))
        #expect(s.settle(hasFirstFrame: true, seeking: false, itemFailed: false) == false, "Nothing held, nothing to let go")
        // A failed item lets the hold go even mid-seek: nothing will land.
        var failing = SourceSwitch()
        failing.open(switching: true); failing.adopt(switching: true)
        #expect(failing.settle(hasFirstFrame: true, seeking: true, itemFailed: true) == true)

        // An open that isn't a switch adopts without holding, and leaves a hold already up (the Floating Player's last switch) to settle.
        var plain = SourceSwitch()
        plain.open(switching: false); plain.newVideo(); plain.adopt(switching: false)
        #expect(!plain.preparing && !plain.holding)
        var held = SourceSwitch()
        held.open(switching: true); held.adopt(switching: true)
        held.open(switching: false); held.newVideo(); held.adopt(switching: false)
        #expect(held.holding, "A hold already up settles by its own rule")

        // A held still that gave up waiting, or whose item failed, lets go once.
        var dropped = SourceSwitch()
        dropped.open(switching: true)
        #expect(!dropped.dropHold() && dropped.preparing, "Nothing held yet: what's preparing stays for its open to settle")
        dropped.adopt(switching: true)
        #expect(dropped.dropHold() && !dropped.holding && !dropped.dropHold())

        // An open that failed rolls the menus back to what's playing: quality, audio and Audio Only.
        var rolled = SourceSwitch()
        rolled.wanted.audio = "en"; rolled.open(switching: false); rolled.newVideo(); rolled.adopt(switching: false); rolled.install(listening: false)
        #expect(rolled.wanted.audio == nil, "A new video starts from its own audio")
        rolled.wanted.audio = "es"; rolled.adopt(switching: false)
        rolled.wanted = SourceSwitch.Choice(quality: 480, audio: "fr", listening: true)
        rolled.open(switching: true); rolled.openFailed(); rolled.rollBack()
        #expect(rolled.wanted == SourceSwitch.Choice(quality: nil, audio: "es", listening: false) && !rolled.preparing)

        // Audio Only: wished for the queue too, so another video keeps the wish; a stream with no audio of its own drops it.
        var listening = SourceSwitch()
        listening.wanted.listening = true; listening.wanted.quality = 1080
        listening.open(switching: false); listening.newVideo()
        #expect(listening.wanted.listening && listening.wanted.quality == nil)
        listening.adopt(switching: false); listening.install(listening: false)
        #expect(!listening.wanted.listening && !listening.installed.listening, "No separate audio to play alone")
        listening.wanted.listening = true; listening.adopt(switching: true); listening.install(listening: true)
        #expect(listening.installed.listening && listening.wanted.listening)
        // Released (another video, Stop), the item's quality goes but whether it played sound alone stays until the next item says.
        listening.wanted.quality = 720; listening.adopt(switching: true)
        listening.released()
        #expect(!listening.holding && !listening.preparing && listening.installed.quality == nil && listening.installed.listening)
        listening.stopped()
        #expect(listening.wanted.quality == nil && listening.wanted.listening, "Stop clears the quality, not the Audio Only wish")
        listening.installedFile()
        #expect(!listening.wanted.listening && !listening.installed.listening, "A file from disk is never sound alone")

        // A new switch during a hold: preparing again under the held frame; the pill keeps its spinner.
        var again = SourceSwitch()
        again.wanted.quality = 720; again.open(switching: true); again.adopt(switching: true)
        again.wanted.quality = 480; again.open(switching: true)
        #expect(again.preparing && again.holding && spinner(again))
        again.adopt(switching: true)
        #expect(!again.preparing && again.holding && again.installed.quality == 480)

        // A new video resets the quality and audio wanted for this one, and whatever was preparing.
        var next = SourceSwitch()
        next.wanted = SourceSwitch.Choice(quality: 720, audio: "es", listening: false)
        next.open(switching: true)
        next.open(switching: false); next.newVideo()
        #expect(next.wanted == SourceSwitch.Choice() && !next.preparing)
    }
}
