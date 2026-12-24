import CoreGraphics
import CoreText
import MediaAccessibility
import TubeCore

/// The Mac's caption settings (System Settings › Accessibility › Captions), read through Media Accessibility. CaptionPlayback
/// takes these as closures, so the dev harness can stand in for a setting without changing the Mac's.
struct SystemCaptionSettings {
    var display: @MainActor () -> SystemCaptionDisplay
    var languages: @MainActor () -> [String]
    var appearance: @MainActor () -> CaptionAppearance

    static let live = SystemCaptionSettings(display: { liveDisplay() }, languages: { liveLanguages() }, appearance: { liveAppearance() })

    /// Posted when the caption settings change, so the overlay restyles while a video plays.
    static let changed = Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String)

    private static func liveDisplay() -> SystemCaptionDisplay {
        switch MACaptionAppearanceGetDisplayType(.user) {
        case .alwaysOn: .alwaysOn
        case .automatic: .automatic
        default: .forcedOnly
        }
    }

    private static func liveLanguages() -> [String] {
        (MACaptionAppearanceCopySelectedLanguages(.user).takeRetainedValue() as? [String]) ?? []
    }

    private static func liveAppearance() -> CaptionAppearance {
        CaptionAppearance.resolve(user: read(.user), default: read(.default))
    }

    private static func read(_ domain: MACaptionAppearanceDomain) -> CaptionAppearance.System {
        var behavior = MACaptionAppearanceBehavior.useValue
        func colour(_ color: CGColor, _ opacity: CGFloat) -> CaptionAppearance.Colour {
            let rgb = color.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? color
            let c = rgb.components ?? [1, 1, 1, 1]
            return c.count >= 3 ? .init(red: c[0], green: c[1], blue: c[2], alpha: opacity)
                : .init(red: c[0], green: c[0], blue: c[0], alpha: opacity)
        }
        let descriptor = MACaptionAppearanceCopyFontDescriptorForStyle(domain, &behavior, .default).takeRetainedValue()
        let fontName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String ?? ""
        let edge: CaptionAppearance.Edge? = switch MACaptionAppearanceGetTextEdgeStyle(domain, &behavior) {
        case .none: CaptionAppearance.Edge.none
        case .raised: .raised
        case .depressed: .depressed
        case .uniform: .outline
        case .dropShadow: .dropShadow
        default: nil
        }
        return .init(fontName: fontName,
                     scale: MACaptionAppearanceGetRelativeCharacterSize(domain, &behavior),
                     text: colour(MACaptionAppearanceCopyForegroundColor(domain, &behavior).takeRetainedValue(),
                                  MACaptionAppearanceGetForegroundOpacity(domain, &behavior)),
                     background: colour(MACaptionAppearanceCopyBackgroundColor(domain, &behavior).takeRetainedValue(),
                                        MACaptionAppearanceGetBackgroundOpacity(domain, &behavior)),
                     window: colour(MACaptionAppearanceCopyWindowColor(domain, &behavior).takeRetainedValue(),
                                    MACaptionAppearanceGetWindowOpacity(domain, &behavior)),
                     windowRadius: MACaptionAppearanceGetWindowRoundedCornerRadius(domain, &behavior),
                     edge: edge)
    }
}
