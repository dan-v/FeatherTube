import AppKit
import SwiftUI
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// Who has the keys: the page, whenever nothing else in the window does.
@MainActor @Suite struct GridKeysTests {
    /// A page's responder in a window that is never shown, beside a field that can hold the keys.
    @MainActor final class Stage {
        let app = AppModel.quiet(), window: NSWindow, field = NSTextField(frame: CGRect(x: 0, y: 0, width: 100, height: 22))
        init() {
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: GridKeys { _ in true }.environment(app))
            host.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
            window.contentView?.addSubview(host); window.contentView?.addSubview(field)
            host.layoutSubtreeIfNeeded()
        }
        var pageHasKeys: Bool { window.firstResponder is GridKeys.KeyView }
        /// Long enough for the page to have taken them, if it was going to.
        func settle() async { try? await Task.sleep(for: .milliseconds(80)) }
    }

    /// Escape in the search field, a video closed: AppKit leaves the keys with the window, where the arrows did nothing.
    @Test func keysNobodyHoldsGoToThePage() async {
        let stage = Stage()
        await until({ stage.pageHasKeys }, "a page that comes takes them")
        stage.window.makeFirstResponder(stage.field)
        await stage.settle()
        #expect(!stage.pageHasKeys, "a field being typed in keeps them")
        stage.window.makeFirstResponder(nil)
        await until({ stage.pageHasKeys })
    }

    @Test func thePageWaitsWhileSomethingCoversIt() async {
        let stage = Stage()
        await until({ stage.pageHasKeys })
        stage.app.showingPalette = true
        await stage.settle()
        stage.window.makeFirstResponder(nil)
        await stage.settle()
        #expect(!stage.pageHasKeys)
        stage.app.showingPalette = false
        await until({ stage.pageHasKeys })
    }

    /// Whichever way a video is left: ⌘., choosing the page under it, Back.
    @Test func leavingAVideoGivesThemBack() async {
        for leave in [{ $0.playback.stop() }, { $0.navigator.selectPage(.latest) }, { $0.goBack() }] as [(AppModel) -> Void] {
            let stage = Stage()
            stage.app.playback.openVideo(.sample(1))
            #expect(stage.app.expandedPlayer)
            await stage.settle()
            stage.window.makeFirstResponder(nil)
            await stage.settle()
            #expect(!stage.pageHasKeys, "the video's page has its own keys")
            leave(stage.app)
            await until({ stage.pageHasKeys })
        }
    }
}
