import Foundation

/// How the app draws captions: the system's caption style (Accessibility › Captions) wherever you changed it, the app's
/// own look everywhere else. Plain values, so the choice is checked without the system's settings.
public struct CaptionAppearance: Equatable, Sendable {
    public struct Colour: Equatable, Sendable {
        public var red, green, blue, alpha: Double
        public init(red: Double, green: Double, blue: Double, alpha: Double) {
            self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
        }
        public static let white = Colour(red: 1, green: 1, blue: 1, alpha: 1)
        public static let clear = Colour(red: 0, green: 0, blue: 0, alpha: 0)
        public static func black(_ alpha: Double) -> Colour { Colour(red: 0, green: 0, blue: 0, alpha: alpha) }
        func near(_ other: Colour) -> Bool {
            abs(red - other.red) < 0.01 && abs(green - other.green) < 0.01 && abs(blue - other.blue) < 0.01 && abs(alpha - other.alpha) < 0.01
        }
    }
    public enum Edge: Sendable, Equatable { case none, raised, depressed, outline, dropShadow }

    /// A font name the system chose; nil is the app's own (the system font, medium).
    public var fontName: String?
    /// Times the app's size for the picture.
    public var scale: Double
    public var text: Colour
    /// Behind each line of text.
    public var background: Colour
    /// Behind the whole caption.
    public var window: Colour
    public var windowRadius: Double
    public var edge: Edge

    public init(fontName: String? = nil, scale: Double = 1, text: Colour = .white, background: Colour = .clear,
                window: Colour = .black(0.55), windowRadius: Double = 6, edge: Edge = .none) {
        self.fontName = fontName; self.scale = scale; self.text = text; self.background = background
        self.window = window; self.windowRadius = windowRadius; self.edge = edge
    }

    /// The app's look: white medium text on a subtle dark box, like its other marks on the picture.
    public static let standard = CaptionAppearance()

    /// What the system's caption settings say, read the same way from its default domain and from yours.
    public struct System: Equatable, Sendable {
        public var fontName: String
        public var scale: Double
        public var text: Colour
        public var background: Colour
        public var window: Colour
        public var windowRadius: Double
        public var edge: Edge?
        public init(fontName: String, scale: Double, text: Colour, background: Colour, window: Colour, windowRadius: Double, edge: Edge?) {
            self.fontName = fontName; self.scale = scale; self.text = text; self.background = background
            self.window = window; self.windowRadius = windowRadius; self.edge = edge
        }
    }

    /// Each setting you changed from the system's default, and the app's own for the rest. The system's default style is a
    /// half-black box behind white system text, near enough the app's that untouched settings keep the app's look exactly.
    public static func resolve(user: System, default system: System) -> CaptionAppearance {
        var result = standard
        if user.fontName != system.fontName, !user.fontName.isEmpty { result.fontName = user.fontName }
        if abs(user.scale - system.scale) > 0.001, user.scale > 0 { result.scale = min(4, max(0.25, user.scale)) }
        if !user.text.near(system.text) { result.text = user.text }
        if !user.background.near(system.background) { result.background = user.background }
        if !user.window.near(system.window) { result.window = user.window }
        if abs(user.windowRadius - system.windowRadius) > 0.01 { result.windowRadius = max(0, user.windowRadius) }
        if user.edge != system.edge, let edge = user.edge { result.edge = edge }
        return result
    }

    /// The text size for a picture this tall: readable in a small window, not shouting full screen.
    public func fontSize(forHeight height: Double) -> Double {
        max(13, min(30, height / 30)) * scale
    }
}
