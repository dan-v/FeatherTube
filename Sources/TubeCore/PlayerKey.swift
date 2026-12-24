import Foundation

/// What one key press means to the video, on the watch page and in full screen (`PlayerKeyboard` does it). Anything that isn't here,
/// Tab and Page Down among them, goes on to the page.
public enum PlayerKey: Equatable, Sendable {
    case playPause
    /// The arrows' 5 seconds, J and L's 10.
    case skip(Double)
    case volume(up: Bool)
    case chapter(forward: Bool)
    case start, end
    case next
    case rewindWithCaptions
    case mute, captions, fullScreen, floatingPlayer, audioOnly
    case loop, highlight
    case speed(Int), frame(Int)
    /// 0 to 9: tenths of the video.
    case tenth(Int)
    case leave
    case shortcuts, upNext, search

    /// `characters` are the event's ignoring modifiers other than Shift. Command and Control belong to menus; with Option only
    /// ← and → are the player's, which move by chapter the way they move by word in text.
    public static func action(keyCode: UInt16, characters: String?, shift: Bool = false, option: Bool = false, commandLike: Bool = false) -> PlayerKey? {
        typealias Code = GridKey.Code
        guard !commandLike else { return nil }
        if option { return keyCode == Code.left ? .chapter(forward: false) : keyCode == Code.right ? .chapter(forward: true) : nil }
        switch keyCode {
        case Code.space: return .playPause
        case Code.left: return .skip(-5)
        case Code.right: return .skip(5)
        case Code.up: return .volume(up: true)
        case Code.down: return .volume(up: false)
        case Code.home: return .start
        case Code.end: return .end
        case Code.escape: return .leave
        default: break
        }
        guard let characters, characters.count == 1 else { return nil }
        // Shift is kept, so < > and ? arrive as themselves on every layout.
        switch characters.lowercased() {
        case "k": return .playPause
        case "j": return shift ? .rewindWithCaptions : .skip(-10)
        case "l": return .skip(10)
        case "n": return shift ? .next : nil   // as on YouTube
        case "m": return .mute
        case "c": return .captions
        case "f": return .fullScreen
        case "i": return .floatingPlayer
        case "a": return .audioOnly
        case "r": return .loop
        case "h": return .highlight
        case ">": return .speed(1)
        case "<": return .speed(-1)
        case ".": return .frame(1)
        case ",": return .frame(-1)
        case "?": return .shortcuts
        case "u": return .upNext
        case "/": return .search
        default: return characters.first?.isASCII == true ? characters.first?.wholeNumberValue.map(PlayerKey.tenth) : nil
        }
    }

    /// Worth holding down. Held, the others are the player's still, but done once: Space would flip between play and pause, F in and
    /// out of full screen.
    public var repeats: Bool {
        switch self {
        case .skip, .volume, .frame: true
        default: false
        }
    }

    /// Opens something in the window, which full screen covers.
    public var opensInWindow: Bool { self == .shortcuts || self == .upNext || self == .search }
}
