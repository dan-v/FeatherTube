import Foundation

/// What a YouTube media address says about the file behind it.
public enum MediaAddress {
    /// The same file on the other server its address names. `mn` lists the servers that hold it, the one asked first, and `fvip` numbers
    /// the machine at the others; YouTube's own player falls back this way. The signature doesn't cover the host. Nil when the address
    /// names no other.
    public static func alternate(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased(), host.hasSuffix(domain),
              let separator = host.range(of: "---") else { return nil }
        let node = host[separator.upperBound...].dropLast(domain.count)
        let named = value("mn", in: parts)?.split(separator: ",") ?? []
        guard let other = named.first(where: { $0 != node }), other.hasPrefix("sn-"),
              other.utf8.allSatisfy({ $0 == 0x2D || (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) }),
              let machine = value("fvip", in: parts).flatMap(Int.init), machine > 0 else { return nil }
        parts.host = "\(host.prefix { $0 == "r" })\(machine)---\(other)\(domain)"
        return parts.url
    }

    /// Names the file whatever address it was signed for this time: its format, when it was encoded (to the microsecond) and its size.
    /// The whole address when that isn't all there.
    public static func file(_ url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host?.hasSuffix(domain) == true,
              let format = value("itag", in: parts), let encoded = value("lmt", in: parts), let size = value("clen", in: parts) else { return url.absoluteString }
        return [format, encoded, size, value("dur", in: parts) ?? "", value("xtags", in: parts) ?? ""].joined(separator: "/")
    }

    /// The public address it's signed for: asked for from another, it's refused.
    public static func viewer(_ url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host?.hasSuffix(domain) == true else { return nil }
        return value("ip", in: parts)
    }

    private static let domain = ".googlevideo.com"
    private static func value(_ name: String, in parts: URLComponents) -> String? { parts.queryItems?.first { $0.name == name }?.value }
}
