import AppKit
import SwiftUI
import Testing
@testable import TestSupport
@testable import FeatherTube

/// The keys that scroll a page, on one with no cards to move between.
@MainActor @Suite struct PageTurnTests {
    static func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
                         characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: code)!
    }

    @Test func shiftTurnsSpaceAroundAndCommandIsAMenus() {
        #expect(PageTurn(Self.key(49)) == .down && PageTurn(Self.key(49, .shift)) == .up)
        #expect(PageTurn(Self.key(121)) == .down && PageTurn(Self.key(115)) == .top)
        #expect(PageTurn(Self.key(49, .command)) == nil && PageTurn(arrow: Self.key(125, .option)) == nil)
        #expect(PageTurn(Self.key(125)) == nil, "cards come first for the arrows")
    }

    @Test func aPageWithoutCardsScrollsWithTheKeys() throws {
        let page = ScrollView { Color.clear.frame(height: 3_000) }
            .background(GridKeys { _ in false }.environment(AppModel.quiet()))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: page)
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? { view as? T ?? view?.subviews.lazy.compactMap { find(type, in: $0) }.first }
        let keys = try #require(find(GridKeys.KeyView.self, in: window.contentView)), scroll = try #require(find(NSScrollView.self, in: window.contentView))
        #expect(window.firstResponder === keys)
        keys.keyDown(with: Self.key(49)); #expect(abs(scroll.pageOffset - 460) < 1, "a page, less a little of the last")
        keys.keyDown(with: Self.key(125)); #expect(abs(scroll.pageOffset - 520) < 1)
        keys.keyDown(with: Self.key(119)); #expect(abs(scroll.pageOffset - 2_500) < 1)
        keys.keyDown(with: Self.key(121)); #expect(abs(scroll.pageOffset - 2_500) < 1, "no further than the end")
        keys.keyDown(with: Self.key(115)); #expect(scroll.pageOffset == 0)
    }
}
