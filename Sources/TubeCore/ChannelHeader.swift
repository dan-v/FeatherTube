import Foundation

/// The top of a channel's page as youtube.com draws it: the banner, the handle, the counts and the description's first lines.
/// Read from the same Videos tab response the page's uploads come from, so it costs no request of its own.
public struct ChannelHeader: Codable, Hashable, Sendable {
    public struct Image: Codable, Hashable, Sendable {
        public let url: URL
        public let width: Int
        public let height: Int
    }
    /// The banner at each size YouTube offers, narrowest first; empty for a channel with none.
    public let banners: [Image]
    /// The header's own avatar, the largest offered.
    public let avatar: URL?
    /// "@3blue1brown".
    public let handle: String?
    /// "8.76M subscribers", in YouTube's words.
    public let subscribers: String?
    /// "247 videos".
    public let videos: String?

    public init(banners: [Image] = [], avatar: URL? = nil, handle: String? = nil, subscribers: String? = nil, videos: String? = nil) {
        self.banners = banners; self.avatar = avatar; self.handle = handle
        self.subscribers = subscribers; self.videos = videos
    }

    /// The narrowest banner at least `pixels` wide, else the widest there is.
    public func banner(forPixels pixels: Int) -> Image? {
        banners.first { $0.width >= pixels } ?? banners.last
    }

    /// Width over height of the banner as YouTube crops it for the web page (about 6:1), or nil without one.
    public var bannerAspect: Double? {
        guard let widest = banners.last, widest.height > 0 else { return nil }
        return Double(widest.width) / Double(widest.height)
    }

    /// The handle, subscribers and videos on one line, the ones there are.
    public var facts: [String] { [handle, subscribers, videos].compactMap { $0 } }

    /// The page header of a channel browse response; nil when there isn't one.
    public static func parse(_ response: [String: Any]) -> ChannelHeader? {
        guard let model = Lockups.path(response, "header", "pageHeaderRenderer", "content", "pageHeaderViewModel") as? [String: Any] else { return nil }
        func clean(_ value: Any?) -> String? {
            (value as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let banners = images(Lockups.path(model, "banner", "imageBannerViewModel", "image", "sources"))
        let avatar = images(Lockups.path(model, "image", "decoratedAvatarViewModel", "avatar", "avatarViewModel", "image", "sources")).last?.url
        // Rows of parts: the handle alone, then subscribers and videos. Placed by what each says, not where it sits.
        let rows = Lockups.path(model, "metadata", "contentMetadataViewModel", "metadataRows") as? [[String: Any]] ?? []
        let parts = rows.flatMap { ($0["metadataParts"] as? [[String: Any]] ?? []).compactMap { clean(Lockups.path($0, "text", "content")) } }
        let handle = parts.first { $0.hasPrefix("@") }
        let subscribers = parts.first { $0.hasSuffix(" subscribers") || $0.hasSuffix(" subscriber") }
        let videos = parts.first { $0.hasSuffix(" videos") || $0.hasSuffix(" video") }
        return ChannelHeader(banners: banners, avatar: avatar, handle: handle, subscribers: subscribers, videos: videos)
    }

    /// Image sources from YouTube's image host, narrowest first.
    private static func images(_ value: Any?) -> [Image] {
        (value as? [[String: Any]] ?? []).compactMap { source -> Image? in
            guard let text = source["url"] as? String,
                  let url = URL(string: text.hasPrefix("//") ? "https:" + text : text), url.scheme == "https",
                  let host = url.host, ["yt3.googleusercontent.com", "yt3.ggpht.com"].contains(host),
                  let width = source["width"] as? Int, let height = source["height"] as? Int, width > 0, height > 0 else { return nil }
            return Image(url: url, width: width, height: height)
        }.sorted { $0.width < $1.width }
    }
}

/// The Videos tab's order, as its Latest / Popular / Oldest chips choose it.
public enum ChannelSort: String, CaseIterable, Sendable {
    case latest, popular, oldest

    public var title: String {
        switch self { case .latest: "Latest"; case .popular: "Popular"; case .oldest: "Oldest" }
    }

    /// The number the chip's continuation carries for this order.
    var code: Int {
        switch self { case .latest: 4; case .popular: 2; case .oldest: 5 }
    }

    /// The continuation a chip on the Videos tab sends: the channel and, wrapped twice, a reload target and the order.
    /// Built here, like the About panel's, so a sorted page costs one request even when the Videos tab came from the cache.
    public static func continuation(channelID: String, sort: ChannelSort, target: UUID = UUID()) -> String {
        let chip = Proto.bytes(1, Data(target.uuidString.lowercased().utf8)) + Proto.number(3, sort.code)
        let inner = Proto.bytes(110, Proto.bytes(3, Proto.bytes(15, Proto.bytes(8, chip))))
        let params = Proto.base64URL(inner).replacingOccurrences(of: "=", with: "%3D")
        return Proto.base64URL(Proto.bytes(80_226_972, Proto.bytes(2, Data(channelID.utf8)) + Proto.bytes(3, Data(params.utf8))))
    }
}
