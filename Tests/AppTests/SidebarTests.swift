import AppKit
import SwiftUI
import Testing
@testable import FeatherTube

@MainActor @Suite struct SidebarTests {
    private struct Rows: View {
        @State private var chosen: Int? = 0
        var body: some View {
            List(selection: $chosen) { SidebarPageLabel(title: "", symbol: "square.fill").tag(0) }.listStyle(.sidebar)
        }
    }

    /// The darkest part of each colour across the middle of a row, end to end: 1 is white.
    private static func darkest(across row: NSView) throws -> [CGFloat] {
        let picture = try #require(row.bitmapImageRepForCachingDisplay(in: row.bounds))
        row.cacheDisplay(in: row.bounds, to: picture)
        return (0..<picture.pixelsWide).compactMap { picture.colorAt(x: $0, y: picture.pixelsHigh / 2)?.usingColorSpace(.sRGB) }
            .filter { $0.alphaComponent == 1 }.map { min($0.redComponent, $0.greenComponent, $0.blueComponent) }
    }

    /// A row's symbol is the accent, and so is all of the chosen row while the sidebar has the keyboard.
    @Test func theSymbolIsWhiteOnARowFilledWithTheAccent() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Rows())
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.close() }
        func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? { view as? T ?? view?.subviews.lazy.compactMap { find(type, in: $0) }.first }
        let table = try #require(find(NSTableView.self, in: window.contentView))
        var white = false, filled = false
        // The symbol hears of the fill a moment after the row is given it.
        for _ in 0..<100 where !white {
            let row = try #require(table.rowView(atRow: 0, makeIfNecessary: true))
            row.isSelected = true; row.isEmphasized = true
            try await Task.sleep(for: .milliseconds(20))
            let darkest = try Self.darkest(across: row)
            white = darkest.contains { $0 > 0.99 }; filled = darkest.contains { $0 < 0.9 }
        }
        #expect(white && filled, "the symbol on the fill")
    }
}
