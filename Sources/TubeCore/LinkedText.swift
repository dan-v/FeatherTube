import Foundation

/// A description or comment read once into its parts: web links, timestamps within the video, and #hashtags.
public enum LinkedText {
    public enum Kind: Equatable, Sendable {
        case link(URL)
        case timestamp(Double)
        case hashtag
    }
    /// `range` is in UTF-16 offsets into the text, as the matchers report them.
    public struct Token: Equatable, Sendable {
        public let range: Range<Int>
        public let kind: Kind
    }

    private static let seekScheme = "feathertube-seek"
    // Built once: a data detector costs far more to make than to run.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    // h:mm:ss, or m:ss with up to three digits of minutes ("75:30" in a long video): ASCII digits only, since `\d` takes
    // other scripts' digits, which `Double` can't read (they sought to 0).
    private static let timestampPattern = try? NSRegularExpression(pattern: #"(?<![0-9:])(?:([0-9]{1,2}):([0-5]?[0-9])|([0-9]{1,3})):([0-5][0-9])(?![0-9]|:[0-9])"#)
    private static let hashtagPattern = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_&#/])#(?=[\p{L}\p{N}_]*\p{L})[\p{L}\p{N}_]+"#)

    /// The parts in text order. A timestamp or hashtag inside a link belongs to the link; timestamps past `duration` are left as text.
    public static func tokens(_ text: String, duration: Double?) -> [Token] {
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        var found: [Token] = []
        func free(_ range: NSRange) -> Bool { !found.contains { $0.range.overlaps(range.location..<NSMaxRange(range)) } }
        for match in detector?.matches(in: text, range: whole) ?? [] {
            if let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                found.append(Token(range: match.range.location..<NSMaxRange(match.range), kind: .link(url)))
            }
        }
        for match in timestampPattern?.matches(in: text, range: whole) ?? [] where free(match.range) {
            let part = { (index: Int) -> Double in
                let range = match.range(at: index)
                return range.location == NSNotFound ? 0 : Double(source.substring(with: range)) ?? 0
            }
            let seconds = part(1) * 3600 + (part(2) + part(3)) * 60 + part(4)
            guard seconds < (duration ?? .greatestFiniteMagnitude) else { continue }
            found.append(Token(range: match.range.location..<NSMaxRange(match.range), kind: .timestamp(seconds)))
        }
        for match in hashtagPattern?.matches(in: text, range: whole) ?? [] where free(match.range) {
            found.append(Token(range: match.range.location..<NSMaxRange(match.range), kind: .hashtag))
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// Links and timestamps as `.link` runs (timestamps as `feathertube-seek:` URLs); hashtags take `hashtag`'s attributes and stay plain text.
    public static func attributed(_ text: String, duration: Double?, hashtag: AttributeContainer? = nil) -> AttributedString {
        var result = AttributedString(text)
        for token in tokens(text, duration: duration) {
            let range = NSRange(location: token.range.lowerBound, length: token.range.count)
            guard let swiftRange = Range(range, in: text),
                  let lower = AttributedString.Index(swiftRange.lowerBound, within: result),
                  let upper = AttributedString.Index(swiftRange.upperBound, within: result) else { continue }
            switch token.kind {
            case .link(let url): result[lower..<upper].link = url
            case .timestamp(let seconds): result[lower..<upper].link = seekURL(seconds)
            case .hashtag: if let hashtag { result[lower..<upper].mergeAttributes(hashtag) }
            }
        }
        return result
    }

    static func seekURL(_ seconds: Double) -> URL? { URL(string: "\(seekScheme):\(Int(seconds))") }

    /// Where a link in a description or comment goes: the video's own time, a page in the app, or the browser.
    public enum Destination: Equatable, Sendable {
        case seek(Double)
        /// A watch link, as written: a link to the video playing with a time only moves the playhead (`PlayerModel.open`).
        case video(String)
        case playlist(String)
        case channel(String)
        case browser
    }

    public static func destination(of url: URL) -> Destination {
        if url.scheme == seekScheme {
            return Double(url.absoluteString.dropFirst(seekScheme.count + 1)).map(Destination.seek) ?? .browser
        }
        switch VideoLink.searchInput(url.absoluteString) {
        case .video: return .video(url.absoluteString)
        case .playlist(let id): return .playlist(id)
        case .channel(let id): return .channel(id)
        // Shorts don't play here, and a handle or any other page is YouTube's to show.
        case .shorts, .search: return .browser
        }
    }
}
