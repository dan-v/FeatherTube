import Foundation

/// What a drop from outside the app carries: links from a browser's address bar or a page, text with a link somewhere in it,
/// or this app's own scheme. Only YouTube links count; Shorts and anything else are left out.
public enum DroppedLinks {
    /// Every route the drop names, in order, once each: the URLs first, then links found in the text. At most `limit`.
    public static func routes(urls: [URL], text: String? = nil, limit: Int = 20) -> [Route] {
        var routes: [Route] = [], seen = Set<String>()
        func add(_ route: Route?) {
            guard let route, routes.count < limit, seen.insert(route.description).inserted else { return }
            routes.append(route)
        }
        for url in urls where !url.isFileURL { add(Route(deepLink: url)) }
        if let text { for word in words(in: text) { add(URL(string: word).flatMap(Route.init(deepLink:))) } }
        return routes
    }

    /// The first YouTube link a selection holds, as handed over (Services: a URL, or text with a link somewhere in it).
    public static func firstLink(urls: [URL], text: String?) -> URL? {
        if let url = urls.first(where: { !$0.isFileURL && Route(deepLink: $0) != nil }) { return url }
        return text.flatMap { words(in: $0).lazy.compactMap { URL(string: $0) }.first { Route(deepLink: $0) != nil } }
    }

    /// The videos among them, by ID, in order.
    public static func videoIDs(urls: [URL], text: String? = nil, limit: Int = 20) -> [String] {
        routes(urls: urls, text: text, limit: limit).compactMap { if case .watch(let id, _) = $0 { id } else { nil } }
    }

    /// The pieces of text that could be links: split at white space and angle brackets, with the punctuation a sentence puts
    /// around a link ("(see https://youtu.be/x)." ) taken off. Long text is only read so far.
    static func words(in text: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "<>\"'“”‘’"))
        let trailing = CharacterSet(charactersIn: ".,;:!?)]}")
        return text.prefix(20_000).components(separatedBy: separators).compactMap { word in
            var word = Substring(word)
            while let first = word.unicodeScalars.first, "([{".unicodeScalars.contains(first) { word = word.dropFirst() }
            // A link inside other text with no space before it (Markdown's `[title](https://…)`, a CSV row's `Title,https://…`):
            // it starts at its scheme.
            if let start = (["https", "http"] + Route.schemes).map({ $0 + "://" }).compactMap({ word.range(of: $0, options: .caseInsensitive)?.lowerBound }).min() {
                word = word[start...]
                // and ends at the next field's comma (YouTube's own links have none).
                if let comma = word.firstIndex(of: ",") { word = word[..<comma] }
            }
            while let last = word.unicodeScalars.last, trailing.contains(last) { word = word.dropLast() }
            return word.contains("://") ? String(word) : nil
        }
    }
}
