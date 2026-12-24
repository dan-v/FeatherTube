import CoreText
import SwiftUI
import TubeCore

struct CaptionOverlay: View {
    let captions: CaptionPlayback
    let height: CGFloat
    var body: some View {
        if let text = captions.text { CaptionText(text: text, appearance: captions.appearance, height: height) }
    }
}

/// A cue in the system's caption style: its font, size, colours and edge where you set them, and otherwise white
/// medium text on a subtle dark box. Each line gets its own background, the whole cue the window behind it.
struct CaptionText: View {
    let text: String
    let appearance: CaptionAppearance
    let height: CGFloat
    var body: some View {
        let size = CGFloat(appearance.fontSize(forHeight: Double(height)))
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(font(size)).foregroundStyle(Self.color(appearance.text))
                    .background { if appearance.edge == .outline { OutlineStroke(text: Text(line).font(font(size)), width: max(1, size / 16)) } }
                    .modifier(CaptionEdge(edge: appearance.edge, size: size))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, appearance.background.alpha > 0 ? size * 0.25 : 0)
                    .background(Self.color(appearance.background))
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, size * 0.55).padding(.vertical, size * 0.22)
        .background(Self.color(appearance.window), in: RoundedRectangle(cornerRadius: appearance.windowRadius, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Caption: \(text)")
    }

    private func font(_ size: CGFloat) -> Font {
        guard let name = appearance.fontName else { return .system(size: size, weight: .medium) }
        return Font(CTFontCreateWithName(name as CFString, size, nil))
    }

    static func color(_ colour: CaptionAppearance.Colour) -> Color {
        Color(.sRGB, red: colour.red, green: colour.green, blue: colour.blue, opacity: colour.alpha)
    }
}

/// The system's text edge styles, drawn as shadows sized to the text.
private struct CaptionEdge: ViewModifier {
    let edge: CaptionAppearance.Edge
    let size: CGFloat
    func body(content: Content) -> some View {
        let step = max(1, size / 18)
        switch edge {
        case .none: content
        case .dropShadow: content.shadow(color: .black.opacity(0.8), radius: step, x: step, y: step)
        case .outline:
            // A real stroke: the text drawn eight times around itself, a hair over 1/16 of the size, plus a soft shadow to
            // round the corners. Stacked blurred shadows faded to a grey halo on thin strokes and yellow-on-black styles.
            // (The stroke itself is `OutlineStroke`, behind the text.)
            content.shadow(color: .black.opacity(0.6), radius: step * 0.5)
        case .raised: content.shadow(color: .black.opacity(0.9), radius: 0, x: step, y: step)
        case .depressed: content.shadow(color: .white.opacity(0.5), radius: 0, x: -step, y: -step).shadow(color: .black.opacity(0.9), radius: 0, x: step * 0.5, y: step * 0.5)
        }
    }
}

/// The text's own shape, eight times around it in black: an outline that stays crisp at any size.
private struct OutlineStroke: View {
    let text: Text
    let width: CGFloat
    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { index in
                let angle = Double(index) * .pi / 4
                text.foregroundStyle(.black).offset(x: width * cos(angle), y: width * sin(angle))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The captions menu: Off and the video's tracks, for the transport's button and the Floating Player.
@MainActor enum CaptionMenu {
    static func available(_ captions: CaptionPlayback) -> Bool { !captions.tracks.isEmpty }
    static func entries(_ captions: CaptionPlayback) -> [MenuEntry] {
        [.check("Off", on: captions.selected == nil) { captions.select(nil) }]
            + captions.tracks.map { track in .check(track.label, on: captions.selected == track.id) { captions.select(track.id) } }
    }
}

/// One button: click turns captions on (the best track: yours, else the creator's, else auto-generated) or off. Holding it lists
/// the tracks, for the rare time you want another.
struct CaptionButton: View {
    let captions: CaptionPlayback
    var body: some View {
        if let spec = PlayerControls.captions(captions) {
            Menu {
                MenuEntries(entries: spec.menu?() ?? [])
            } label: {
                Image(systemName: spec.symbol)
            } primaryAction: { spec.perform() }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(PlayerIconStyle())
                .help(spec.help)
                .accessibilityLabel(spec.label)
        }
    }
}
