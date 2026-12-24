import Foundation

/// A channel's About panel: what YouTube's "more about this channel" sheet shows, in its own wording.
public struct ChannelAbout: Hashable, Sendable {
    public struct Link: Hashable, Sendable {
        public let title: String
        /// As YouTube shows it, "patreon.com/3blue1brown".
        public let display: String
        public let url: URL
    }
    public let description: String
    public let subscribers: String?
    public let videos: String?
    public let views: String?
    /// "Joined Mar 3, 2015".
    public let joined: String?
    public let country: String?
    public let links: [Link]

    /// The counts and dates on one line, in YouTube's words.
    public var facts: [String] { [subscribers, videos, views, joined, country].compactMap { $0 } }

    /// The panel's continuation, as the channel header's "more" link sends it: the channel and a panel ID wrapped twice.
    /// Built here so the panel costs one request rather than a channel page and then the panel.
    public static func continuation(channelID: String, panel: UUID = UUID()) -> String {
        let inner = Proto.bytes(110, Proto.bytes(3, Proto.bytes(19, Proto.bytes(1, Data(panel.uuidString.lowercased().utf8)))))
        let params = Proto.base64URL(inner).replacingOccurrences(of: "=", with: "%3D")
        return Proto.base64URL(Proto.bytes(80_226_972, Proto.bytes(2, Data(channelID.utf8)) + Proto.bytes(3, Data(params.utf8))))
    }

    /// The panel's response; nil when it doesn't hold the about view model.
    public static func parse(_ response: [String: Any]) -> ChannelAbout? {
        guard let model = JSONTree.object("aboutChannelViewModel", in: response) else { return nil }
        func text(_ key: String) -> String? {
            let value = (model[key] as? String) ?? (Lockups.path(model, key, "content") as? String)
            return value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        let links = (model["links"] as? [[String: Any]] ?? []).compactMap { item -> Link? in
            guard let link = item["channelExternalLinkViewModel"] as? [String: Any],
                  let display = Lockups.path(link, "link", "content") as? String, !display.isEmpty else { return nil }
            let title = Lockups.path(link, "title", "content") as? String ?? display
            let runs = Lockups.path(link, "link", "commandRuns") as? [[String: Any]] ?? []
            let redirect = runs.compactMap { Lockups.path($0, "onTap", "innertubeCommand", "urlEndpoint", "url") as? String }.first
            guard let url = destination(redirect: redirect, display: display) else { return nil }
            return Link(title: title, display: display, url: url)
        }
        return ChannelAbout(description: text("description") ?? "", subscribers: text("subscriberCountText"), videos: text("videoCountText"),
                            views: text("viewCountText"), joined: text("joinedDateText"), country: text("country"), links: links)
    }

    /// Where a link goes: the target inside YouTube's redirect (`q`), else the shown text. Web addresses only.
    static func destination(redirect: String?, display: String) -> URL? {
        let target = redirect.flatMap(URLComponents.init(string:))?.queryItems?.first { $0.name == "q" }?.value
        let candidate = target ?? (display.contains("://") ? display : "https://" + display)
        guard let url = URL(string: candidate), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }
}

/// Just enough protocol-buffer writing for a continuation token: length-delimited fields.
enum Proto {
    static func bytes(_ field: Int, _ payload: Data) -> Data {
        varint(field << 3 | 2) + varint(payload.count) + payload
    }
    /// A varint field.
    static func number(_ field: Int, _ value: Int) -> Data { varint(field << 3) + varint(value) }
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }
    private static func varint(_ value: Int) -> Data {
        var value = UInt64(value), out = Data()
        repeat {
            let low = UInt8(value & 0x7F)
            value >>= 7
            out.append(value == 0 ? low : low | 0x80)
        } while value != 0
        return out
    }
}
