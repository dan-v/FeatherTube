import Testing
@testable import TestSupport
@testable import FeatherTube

/// When the controls over the picture come and go.
@MainActor @Suite struct ControlsAutoHideTests {
    let controls = ControlsAutoHide(rests: 0.05, leaves: 0.05)

    @Test func theyGoOnceThePointerRests() async {
        #expect(controls.visible, "up to begin with")
        controls.poke()
        await until({ !controls.visible })
        controls.poke()
        #expect(controls.visible)
    }

    /// Without waiting for the time at rest, which is longer.
    @Test func theyGoSoonerOnceItLeaves() async {
        let patient = ControlsAutoHide(rests: 3600, leaves: 0.05)
        patient.poke()
        patient.pointerLeft()
        await until({ !patient.visible })
    }

    /// The page scrolled away under a still pointer: they came back for a moment, over nothing anyone did.
    @Test func leavingDoesntBringThemBack() async {
        controls.poke()
        await until({ !controls.visible })
        controls.pointerLeft()
        #expect(!controls.visible)
    }

    @Test func theyStayWhilePausedOrUnderThePointer() async {
        controls.holdsOpen = true
        controls.poke()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(controls.visible, "paused")
        controls.holdsOpen = false; controls.pointerOnControls = true
        controls.poke()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(controls.visible, "the pointer is on them")
        controls.pointerOnControls = false
        await until({ !controls.visible })
    }
}
