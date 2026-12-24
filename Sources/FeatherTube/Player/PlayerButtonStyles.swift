import SwiftUI

/// Player bar icons: one size and weight, a soft circle on hover, a little give when pressed.
struct PlayerIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { IconBody(configuration: configuration) }
    private struct IconBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label.font(Icon.player)
                .frame(width: 32, height: 32)
                .background(Circle().fill(hovering && enabled ? Fill.onVideoHover : .clear))
                .scaleEffect(configuration.isPressed ? Motion.press(Motion.pressRound) : 1)
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .animation(Motion.fast, value: hovering)
                .animation(Motion.hover, value: configuration.isPressed)
        }
    }
}

/// A round glass button over video (regular material before macOS 26).
struct GlassCircleStyle: ButtonStyle {
    var diameter: CGFloat
    func makeBody(configuration: Configuration) -> some View { GlassBody(configuration: configuration, diameter: diameter) }
    private struct GlassBody: View {
        let configuration: ButtonStyleConfiguration
        let diameter: CGFloat
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            // Disabled (±10 while a video opens), only the glyph dims, as on the mini picture's discs: the glass stays.
            configuration.label.opacity(enabled ? 1 : 0.45)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .floatingSurface(in: Circle())
                .scaleEffect(configuration.isPressed ? Motion.press(Motion.pressRound) : 1)
                .animation(Motion.hover, value: configuration.isPressed)
        }
    }
}
