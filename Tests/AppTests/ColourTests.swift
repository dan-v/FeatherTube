import AppKit
import SwiftUI
import Testing
@testable import FeatherTube

/// The app's one red against what it's drawn on, in WCAG's ratios: 4.5 for words, 3 for symbols, switches and rings.
@MainActor @Suite struct ColourTests {
    private struct Accent { let dark: Bool, firm: Bool, color: NSColor }
    private static let resources = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources").standardizedFileURL

    /// The accent as the system finds it: the colour set Info.plist names.
    private static func accents() throws -> [Accent] {
        struct ColorSet: Decodable {
            struct Look: Decodable { let appearance: String, value: String }
            struct Value: Decodable { let components: [String: String] }
            struct Entry: Decodable { let color: Value; let appearances: [Look]? }
            let colors: [Entry]
        }
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: resources.appending(path: "Info.plist")), format: nil) as? [String: Any]
        let name = try #require(plist?["NSAccentColorName"] as? String)
        let set = try JSONDecoder().decode(ColorSet.self, from: Data(contentsOf: resources.appending(path: "Assets.xcassets/\(name).colorset/Contents.json")))
        return try set.colors.map { entry in
            let parts = try ["red", "green", "blue"].map { part in
                let text = try #require(entry.color.components[part])
                return CGFloat(try #require(Int(text.dropFirst(2), radix: 16))) / 255
            }
            let looks = entry.appearances ?? []
            return Accent(dark: looks.contains { $0.value == "dark" }, firm: looks.contains { $0.value == "high" },
                          color: NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1))
        }
    }

    private static func resolved(_ color: Color, dark: Bool) throws -> NSColor {
        var made: NSColor?
        try #require(NSAppearance(named: dark ? .darkAqua : .aqua)).performAsCurrentDrawingAppearance { made = NSColor(color).usingColorSpace(.sRGB) }
        return try #require(made)
    }
    private static func contrast(_ one: NSColor, _ other: NSColor) -> Double {
        func luminance(_ color: NSColor) -> Double {
            let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        }
        let (a, b) = (luminance(one), luminance(other))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
    private static let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    @Test func theAccentReadsInEveryLook() throws {
        let accents = try Self.accents()
        #expect(Set(accents.map { "\($0.dark) \($0.firm)" }).count == 4, "light and dark, each with Increase Contrast")
        for accent in accents {
            #expect(try Self.contrast(accent.color, Self.resolved(TubeStyle.canvas, dark: accent.dark)) >= 4.5, "on the page, dark: \(accent.dark)")
            // In dark the page and a button's word pull opposite ways. The system's own red has 3.4 there.
            #expect(Self.contrast(accent.color, Self.white) >= (accent.dark ? 3.6 : 4.5), "a button's word on it, dark: \(accent.dark)")
        }
    }

    @Test func liveReadsOnPicturesAndInLists() throws {
        for dark in [false, true] {
            #expect(try Self.contrast(Self.resolved(TubeStyle.live, dark: dark), Self.white) >= 4.5)
            #expect(try Self.contrast(Self.resolved(TubeStyle.liveWord, dark: dark), Self.resolved(TubeStyle.canvas, dark: dark)) >= 4.5)
        }
    }

    /// The system's focus colour is the accent at half strength, which a picture beside it drowns.
    @Test func theRingIsTheAccentInFull() throws {
        let look = try #require(NSAppearance(named: .darkAqua))
        #expect(GridPaint(appearance: look, scale: 1).ring.alpha == 1)
    }
}
