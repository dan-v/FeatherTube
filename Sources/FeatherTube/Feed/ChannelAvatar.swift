import SwiftUI

struct ChannelAvatar: View {
    let size: CGFloat
    let url: URL?
    /// Decoded size; YouTube's image host serves the picture at this size too. Larger only where the avatar is (the channel header).
    var pixels = 64
    /// A regular expression per card per render adds up, and a feed repeats few channels. Rewritten only when drawn, never when merely passed along.
    @MainActor private static var sized: [String: URL] = [:]
    @MainActor static func sized(_ url: URL, _ pixels: Int) -> URL? {
        let key = pixels == 64 ? url.absoluteString : url.absoluteString + "#\(pixels)"
        if let known = sized[key] { return known }
        let raw = url.absoluteString
        let secure = raw.hasPrefix("//") ? "https:" + raw : raw
        let result = URL(string: secure.replacingOccurrences(of: "=s[0-9]+", with: "=s\(pixels)", options: .regularExpression))
        if sized.count > 2000 { sized.removeAll(keepingCapacity: true) }
        sized[key] = result
        return result
    }
    var body: some View {
        // No initial-letter text underneath: it costs a text layout per card for a picture nearly every channel has.
        RemoteArtwork(url: url.flatMap { Self.sized($0, pixels) }, pixels: pixels, clips: false)
            .frame(width: size, height: size)
            // Under a picture on its way, or for good where the listing has none. This form doesn't read the safe area on every scrolled frame.
            .background { if url != nil { TubeStyle.placeholder } else { Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.quaternary) } }
            .clipShape(Circle()).accessibilityHidden(true)
    }
}
