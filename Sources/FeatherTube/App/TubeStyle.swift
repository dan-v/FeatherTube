import QuartzCore
import SwiftUI

enum TubeStyle {
    // One red, the icon's. As the accent it's in Resources/Assets.xcassets, where the system finds it for buttons, switches, selection
    // and focus; someone who chose an accent of their own in System Settings has that instead. What's here is red for everyone.
    /// How far you've watched, and the playhead. They're drawn over pictures, so the same in both appearances.
    static let progress = Color(nsColor: rgb(0xF5222D))
    /// LIVE: a chip deep enough for its white word, and the word alone in a list.
    static let live = Color(nsColor: rgb(0xE3202B)), liveWord = adaptive(dark: 0xFF3338, light: 0xE3202B)
    /// The page's outer margin (`Space.gutter`). Spacing elsewhere keeps to the 4 pt grid in `Space`.
    static let gutter: CGFloat = Space.gutter
    // Neutral greys, as the system's own: the blue cast these had fought the sidebar's material and the pictures.
    static let canvas = adaptive(dark: 0x1B1B1B, light: 0xFFFFFF)
    static let surface = adaptive(dark: 0x262626, light: 0xF5F5F5)
    /// The one status colour: the toast's glyph. Errors are otherwise a sentence in .primary with a glyph in .secondary.
    static let warning = Color.orange
    /// Behind a picture that hasn't arrived yet.
    static let placeholder = adaptive(dark: 0x262626, light: 0xEBEBEB)
    // Increase Contrast arrives as the high-contrast appearance, so these follow it with no view observing anything.
    static let line = Color(nsColor: NSColor(name: nil) { NSColor.labelColor.withAlphaComponent(highContrast($0) ? 0.2 : 0.07) })

    // One type scale for the app: Apple's macOS text styles, so sizes and weights match the rest of the Mac, nothing below 10 pt.
    // Shorthands for `TextStyle`'s fonts, which are the ramp.
    static let cardTitle = TextStyle.cardTitle.font
    static let cardMeta = TextStyle.cardMeta.font
    static let body = TextStyle.body.font
    static let bodyEmphasis = TextStyle.bodyEmphasis.font
    static let meta = TextStyle.meta.font
    static let metaEmphasis = TextStyle.metaEmphasis.font
    static let duration = metaEmphasis.monospacedDigit()
    /// Buttons and readouts that change while you look at them (times, counts).
    static let control = TextStyle.control.font
    /// Duration badges, stack counts.
    static let badge = TextStyle.badge.font
    /// `.primary` at `alpha`, or at `increased` under Increase Contrast. For the faint fills and edges a view draws itself;
    /// the system's own styles (.secondary, .tertiary) already follow it.
    static func primary(_ alpha: CGFloat, increased: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { NSColor.labelColor.withAlphaComponent(highContrast($0) ? increased : alpha) })
    }
    /// A floating thing's hairline edge (`Elevation`, the hover lift): white 0.10 in dark, black 0.08 in light, firm under
    /// Increase Contrast.
    static let edge = Color(nsColor: NSColor(name: nil) { appearance in
        if highContrast(appearance) { return NSColor.labelColor.withAlphaComponent(0.5) }
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)
    })
    static let modalEdge = primary(0.08, increased: 0.5)
    /// A button's height on a page, and a field's beside one.
    static let controlHeight: CGFloat = 28
    /// Secondary text over the picture: white at `alpha`, firm (0.88) under Increase Contrast, which `.secondary` would
    /// follow but a fixed white didn't.
    static func onVideo(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { NSColor.white.withAlphaComponent(highContrast($0) ? max(alpha, 0.88) : alpha) }
    }
    static let onVideoSecondary = Color(nsColor: onVideo(0.6))
    private static func highContrast(_ appearance: NSAppearance) -> Bool {
        let name = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
        return name == .accessibilityHighContrastAqua || name == .accessibilityHighContrastDarkAqua
    }
    private static func adaptive(dark: Int, light: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { rgb($0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light) })
    }
    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }
}

/// The app's motion, in one place, so everything moves with the same character. Every animation here
/// changes transforms or opacity only, and each is scoped to the value that drives it.
enum Motion {
    /// Things that respond to you: pills, menus, the mini player. Springs settle without overshoot.
    static var snappy: Animation { reduced ? fade : spring }
    /// Whatever changes its place, its size or its angle, a scroll by the app included: it's there at once under Reduce Motion, where
    /// `snappy`'s fade would still slide it.
    static var move: Animation? { reduced ? nil : spring }
    private static let spring = Animation.spring(response: 0.32, dampingFraction: 1)
    static var scroll: Animation? { move }
    /// Hover and press: quick enough to feel attached to the pointer.
    static var hover: Animation { reduced ? fast : .spring(response: 0.22, dampingFraction: 1) }
    /// Overlays, controls and whole pages coming and going.
    static let fade = Animation.easeOut(duration: fadeSeconds)
    /// Getting out of the way of something larger.
    static let exit = Animation.easeIn(duration: 0.12)
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// The little give of a pressed button.
    static func press(_ scale: CGFloat) -> CGFloat { reduced ? 1 : scale }

    /// The same character for motion that runs in the render server (springs on layers). Critically damped.
    struct LayerSpring {
        let stiffness: CGFloat, damping: CGFloat
        func animation(_ keyPath: String) -> CASpringAnimation {
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.mass = 1; animation.stiffness = stiffness; animation.damping = damping
            animation.duration = animation.settlingDuration
            return animation
        }
    }
    static let hero = LayerSpring(stiffness: 240, damping: 31)
    static let zoomIn = LayerSpring(stiffness: 210, damping: 29)
    static let zoomOut = LayerSpring(stiffness: 260, damping: 32.2)
    /// The eases' durations, for layer animations that take seconds.
    static let fastSeconds: CFTimeInterval = 0.12, fadeSeconds: CFTimeInterval = 0.20, breatheSeconds: CFTimeInterval = 1.1
    static let layerFade: CFTimeInterval = fastSeconds
    /// When the hero spring is within a few points of its place.
    static let heroLanding: CFTimeInterval = 0.5
    /// Details rising under the stage, captions making room for the controls. A move too, so none under Reduce Motion.
    static var settle: Animation? { reduced ? nil : .spring(response: 0.38, dampingFraction: 0.9) }
    /// Small state changes under the pointer, artwork arriving.
    static let fast = Animation.easeOut(duration: fastSeconds)
    /// The skeleton pulse and the ambient glow's crossfade; the only things that loop.
    static let breathe = Animation.easeInOut(duration: breatheSeconds)
    /// Every scale-in: notices, the mini picture, the bezel.
    static let enterScale: CGFloat = 0.94
    static let pressTile: CGFloat = 0.98
    static let pressRound: CGFloat = 0.92
    /// Hover intent, for cards and rail rows alike, and the skeleton's delay, in milliseconds.
    static let dwellResolve = 150, dwellPreview = 450, dwellSkeleton = 150
    /// The staged toolbar change after Back or Show, in milliseconds.
    static let chromeDelay = 220, sidebarDelay = 90
    static var notice: AnyTransition { reduced ? .opacity : .opacity.combined(with: .scale(scale: enterScale)) }
}

// MARK: - Buttons
//
// Three kinds, and no others outside the player's own controls:
//   `pageButtons()`, `primaryButton()`  the system's bordered capsule, for what you can do on a page
//   `QuietButtonStyle`                  a glyph or a word beside content, with no chrome until it's under the pointer
//   `RowHover`                          a whole row that opens something

extension View {
    /// The buttons and menus on a page: the system's own bordered capsule, so hover, press, focus, Show Borders, Increase Contrast
    /// and an inactive window are the system's too.
    func pageButtons() -> some View {
        buttonStyle(.bordered).menuStyle(.button).buttonBorderShape(.capsule).controlSize(.large)
    }
    /// The one primary action in view.
    func primaryButton() -> some View {
        buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
    }
}

/// A glyph or a short word with no chrome at rest: secondary, with the shared hover behind it.
struct QuietButtonStyle: ButtonStyle {
    var font: Font = Icon.regular
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(font).foregroundStyle(.secondary)
            .padding(.horizontal, Space.s6)
            .frame(minWidth: TubeStyle.controlHeight, minHeight: TubeStyle.controlHeight)
            .modifier(HoverFill(pressed: configuration.isPressed, bordered: true))
    }
}

/// A row that highlights under the pointer, and stays so while it's the chosen one.
struct RowHover: ButtonStyle {
    var selected = false
    /// The pointer came or went (nothing is said for a row that leaves from under it).
    var hovered: ((Bool) -> Void)? = nil
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(HoverFill(pressed: configuration.isPressed || selected, hovered: hovered))
    }
}

/// The app's one hover: `Fill.hover` under the pointer, `Fill.selected` pressed or chosen, at `Radius.control`.
private struct HoverFill: ViewModifier {
    let pressed: Bool
    /// A button that would otherwise show no edge gets one when the system is asked to show borders.
    var bordered = false
    var hovered: ((Bool) -> Void)? = nil
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityShowBorders) private var showBorders
    func body(content: Content) -> some View {
        let shape = Radius.shape(Radius.control)
        content
            .background(pressed ? Fill.selected : hovering && enabled ? Fill.hover : .clear, in: shape)
            .overlay { if bordered && showBorders { shape.strokeBorder(TubeStyle.edge, lineWidth: 1) } }
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
            .onHover { hovering = $0; hovered?($0) }
    }
}

// MARK: - Design tokens (docs/DESIGN.md, "Tokens")

/// A 4 pt grid. Views use the semantic names; the numbered steps are for the rare spacing that has no name.
enum Space {
    static let s2: CGFloat = 2, s4: CGFloat = 4, s6: CGFloat = 6, s8: CGFloat = 8, s12: CGFloat = 12
    static let s16: CGFloat = 16, s24: CGFloat = 24, s32: CGFloat = 32, s48: CGFloat = 48
    /// The page's outer margin.
    static let gutter: CGFloat = 24
    /// Anything floating over the page (mini picture, toasts, the selection bar) sits this far from the edge.
    static let float: CGFloat = 24
    /// Inside a panel.
    static let panel: CGFloat = 16
    static let gridColumn: CGFloat = 20
    static let gridRow: CGFloat = 32
    /// Thumbnail to the text under it.
    static let cardText: CGFloat = 10
    /// A chip's distance from its thumbnail's corner.
    static let chipInset: CGFloat = 6
    /// Between sections of one page.
    static let section: CGFloat = 24
}

/// Four corner radii, always continuous.
enum Radius {
    static let chip: CGFloat = 4
    static let control: CGFloat = 6
    static let card: CGFloat = 10
    static let panel: CGFloat = 14
    static func shape(_ radius: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }
}

/// Label-relative fills, so they read on any surface in either appearance.
enum Fill {
    // Doubled under Increase Contrast, so a pill or a selected row still has an edge against the page.
    static let hover = TubeStyle.primary(0.06, increased: 0.12)
    static let selected = TubeStyle.primary(0.10, increased: 0.20)
    static let onVideoHover = Color.white.opacity(0.14)
    static let onVideoPill = Color.white.opacity(0.12)
    static let onVideoPillOverridden = Color.white.opacity(0.24)
}

/// The four kinds of surface. A view picks one and never mixes its own.
enum Surface {
    static let raised = TubeStyle.surface
    /// Everything drawn on a picture: chips, discs, notice pills. White text and glyphs, no shadow.
    static let overVideo = Color.black.opacity(0.55)
}

/// Symbol fonts. Chrome glyphs are medium; filled play/pause is the one semibold glyph.
enum Icon {
    static let small = Font.system(size: 11, weight: .medium)
    static let regular = Font.system(size: 14, weight: .medium)
    static let player = Font.system(size: 15, weight: .medium)
    static let skip = Font.system(size: 17, weight: .medium)
    static let play = Font.system(size: 20, weight: .semibold)
    static let message = Font.system(size: 28, weight: .medium)
}

/// Three heights of floating. Each is a shadow plus a hairline edge, which is what keeps a dark picture from dissolving into
/// a dark page. Light mode halves the shadow and darkens the edge instead.
enum Elevation {
    case lift, float, modal
    var opacity: Double { switch self { case .lift: 0.24; case .float: 0.32; case .modal: 0.40 } }
    var radius: CGFloat { switch self { case .lift: 12; case .float: 20; case .modal: 32 } }
    var y: CGFloat { switch self { case .lift: 6; case .float: 10; case .modal: 16 } }
    var edgeWidth: CGFloat { self == .modal ? 1 : 0.5 }
}

extension TubeStyle {
    /// The type ramp: Apple's macOS text styles and nothing else, so sizes and line heights are the system's (Large Title 26,
    /// Title 1 22, Title 2 17, Title 3 15, Body 13, Callout 12, Subheadline 11, Footnote 10). Weights are regular, semibold
    /// for emphasis, and bold only for headings of 17 pt and up. No tracking: SF sets its own at every size, and more on top
    /// pinched the headings. One semibold thing per region: on a card, the title. Apply with `tubeFont(_:)`.
    enum TextStyle {
        case display, pageTitle, sectionTitle, feedSection, cardTitle, cardMeta, body, reading, bodyEmphasis, control, meta, metaEmphasis, badge
        var font: Font {
            switch self {
            case .display: .largeTitle.weight(.bold)
            case .pageTitle: .title.weight(.semibold)
            case .sectionTitle: .title3.weight(.semibold)
            // A page's own sections (Today, Yesterday, Recommended): Title 2 emphasised, a clear step over the cards.
            case .feedSection: .title2.weight(.bold)
            // A video's title on a card or row: Body emphasised, so it leads the quieter details under it.
            case .cardTitle, .bodyEmphasis: .body.weight(.semibold)
            case .body, .reading: .body
            // A card's channel · date: Callout, a point over `meta`, for the line you scan most.
            case .cardMeta: .callout
            case .control: Font.callout.weight(.semibold).monospacedDigit()
            case .meta: .subheadline
            case .metaEmphasis: .subheadline.weight(.semibold)
            case .badge: Font.footnote.weight(.semibold).monospacedDigit()
            }
        }
        /// A card's title opens up by a point between its two lines (17 pt lines), which a 13 pt title across the card's whole
        /// width wants; elsewhere `cardTitle` is the plain font.
        var lineSpacing: CGFloat {
            switch self { case .reading: 3; case .cardTitle: 1; default: 0 }
        }
    }
}

extension View {
    /// A step of the type ramp: font and line spacing together.
    func tubeFont(_ style: TubeStyle.TextStyle) -> some View {
        font(style.font).lineSpacing(style.lineSpacing)
    }
    /// A title step that is also a heading to VoiceOver, so its rotor can jump between a page's sections (day headers, Up
    /// next, More to watch, Comments) as on a web page. Not folded into `tubeFont`, which every card's text uses.
    func tubeHeading(_ style: TubeStyle.TextStyle) -> some View {
        tubeFont(style).accessibilityAddTraits(.isHeader)
    }

    /// A shadow and a hairline edge for something floating. `opaque` casts the shadow from a black copy of the shape behind
    /// the content (pictures, whose own pixels shouldn't each cast one); otherwise the content itself casts it (glass).
    func elevation<S: InsettableShape>(_ level: Elevation, in shape: S, opaque: Bool = false) -> some View {
        modifier(ElevationModifier(level: level, shape: shape, opaque: opaque))
    }
}

private struct ElevationModifier<S: InsettableShape>: ViewModifier {
    let level: Elevation
    let shape: S
    let opaque: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let shadow = Color.black.opacity(dark ? level.opacity : level.opacity / 2)
        let edge: Color = level == .modal ? TubeStyle.modalEdge : TubeStyle.edge
        let edged = content.overlay { shape.strokeBorder(edge, lineWidth: level.edgeWidth).allowsHitTesting(false) }
        if opaque {
            edged.background { shape.fill(Color.black).shadow(color: shadow, radius: level.radius, y: level.y) }
        } else {
            edged.shadow(color: shadow, radius: level.radius, y: level.y)
        }
    }
}

/// A label on a picture: durations, LIVE, Members, a stack's count.
struct Chip: View {
    enum Style { case overVideo, live }
    let text: String
    var symbol: String? = nil
    var style = Style.overVideo
    var font: Font = TubeStyle.duration
    var capsule = false
    var body: some View {
        HStack(spacing: Space.s4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text)
        }
        .font(font).foregroundStyle(.white)
        .padding(.horizontal, capsule ? 7 : 5).padding(.vertical, 2)
        .background { if capsule { Capsule().fill(fill) } else { Radius.shape(Radius.chip).fill(fill) } }
    }
    private var fill: Color { style == .live ? TubeStyle.live : Surface.overVideo }
}

/// The column a list of rows (playlists) sits in: left aligned at the gutter, at most 880 wide, so a row's
/// picture, text and trailing actions stay within one reach of the eye on a wide window.
enum LibraryList {
    static let width: CGFloat = 880
}

extension View {
    /// `Elevation.lift` under the pointer, for a picture that opens something (a feed or playlist card): the shadow from a shape
    /// behind it and the hairline edge over it, both faded, so nothing is rebuilt and the picture (or a playing preview) never
    /// re-renders. No scaling, which resampled the picture soft.
    func hoverLift(_ hovering: Bool, radius: CGFloat = Radius.card) -> some View { modifier(HoverLift(hovering: hovering, radius: radius)) }
}

private struct HoverLift: ViewModifier {
    let hovering: Bool
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = Radius.shape(radius), dark = scheme == .dark
        content
            .background {
                shape.fill(TubeStyle.canvas)
                    .shadow(color: .black.opacity(dark ? Elevation.lift.opacity : Elevation.lift.opacity / 2), radius: Elevation.lift.radius, y: Elevation.lift.y)
                    .opacity(hovering ? 1 : 0)
            }
            .overlay {
                shape.strokeBorder(TubeStyle.edge, lineWidth: Elevation.lift.edgeWidth)
                    .opacity(hovering ? 1 : 0).allowsHitTesting(false)
            }
            .animation(Motion.hover, value: hovering)
    }
}

extension View {
    /// Floating chrome over content (notices, the palette, the scrub preview): Liquid Glass on macOS 26,
    /// the regular material before it. Reading surfaces and thumbnails stay solid.
    /// Materials already turn opaque under Reduce Transparency; Increase Contrast adds an edge, since a floating
    /// surface over a busy grid otherwise has none.
    func floatingSurface<S: Shape>(in shape: S) -> some View { modifier(FloatingSurface(shape: shape)) }
}

private struct FloatingSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.glassEffect(.regular, in: shape).overlay { if contrast == .increased { shape.stroke(.primary.opacity(0.6), lineWidth: 1) } }
    }
}

/// The palette and the shortcut sheet: one dimming behind, one backing under the glass (bright thumbnails showed through
/// the text with less), one place below the toolbar.
enum ModalPanel {
    static let scrim = Color.black.opacity(0.24)
    static let backing = Color(nsColor: .windowBackgroundColor).opacity(0.94)
    static let top: CGFloat = 80
}

/// A control shown with its row under the pointer, and also while it has the keyboard's focus (Full Keyboard Access, Tab):
/// at opacity 0 it was focused and pressed unseen.
private struct HoverReveal: ViewModifier {
    let shown: Bool
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused).opacity(shown || focused ? 1 : 0)
    }
}
extension View {
    func revealed(_ shown: Bool) -> some View { modifier(HoverReveal(shown: shown)) }
}
