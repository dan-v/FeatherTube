import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The browsing page as a view: what it asks of the window around it.
@MainActor @Suite struct FeedScreenTests {
    /// The placeholder cards are as wide as the page last measured. As the page's minimum width they kept it from getting narrower
    /// with its window, and the split view put it over the sidebar instead.
    @Test func aPageOfPlaceholdersGetsNarrowerWithItsWindow() async {
        let app = AppModel.quiet()
        app.library.refreshCurrent()
        let host = NSHostingController(rootView: FeedScreen().environment(app))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1400, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host.view
        host.view.frame = CGRect(x: 0, y: 0, width: 1400, height: 800)
        host.view.layoutSubtreeIfNeeded()
        // The placeholders come in after a moment, so a quick load shows none.
        try? await Task.sleep(for: .milliseconds(Motion.dwellSkeleton + 400))
        host.view.layoutSubtreeIfNeeded()
        #expect(app.library.refreshing)
        #expect(host.sizeThatFits(in: CGSize(width: 700, height: 600)).width <= 700)
        window.close()
    }
}

/// What a failed page looks like: the network's symbol only when the network failed.
@MainActor @Suite struct FailedPageTests {
    @Test func theSymbolFollowsWhatWentWrong() {
        #expect(PageMessage(failed: "", "The Internet connection appears to be offline.") {}.symbol == "wifi.slash")
        #expect(PageMessage(failed: "", SessionRejected().localizedDescription) {}.symbol == "person.crop.circle.badge.exclamationmark")
        #expect(PageMessage(failed: "", "ERROR: [youtube:tab] x: Unable to extract data") {}.symbol == "exclamationmark.triangle")
    }

    /// Nothing a person reads names a status code or an account's plumbing.
    @Test func anErrorHasNoCodes() {
        for said in [HTTPFailure(status: 403).localizedDescription, SessionRejected().localizedDescription]
            + ["sabr", "drm", "forbidden", "logged_out", "solve", "new"].map(PremiumHealth.describe) {
            #expect(!said.contains("40") && !said.contains("HTTP") && !said.contains("SABR") && !said.contains("solver") && !said.contains("session"), "\(said)")
        }
    }
}
