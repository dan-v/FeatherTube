import Foundation

/// What the ⌘K palette is limited to, typed as the query's first character: `>` commands, `@` channels, `?` a YouTube
/// search.
public enum PaletteScope: String, CaseIterable, Sendable {
    case commands = ">", channels = "@", youtube = "?"

    /// The chip's words.
    public var name: String {
        switch self {
        case .commands: "Commands"
        case .channels: "Channels"
        case .youtube: "Search YouTube"
        }
    }

    /// A prefix as the first character scopes what follows; the space after it is optional. Text without one is unscoped.
    public static func parse(_ text: String) -> (scope: PaletteScope?, query: String) {
        guard let first = text.first, let scope = PaletteScope(rawValue: String(first)) else { return (nil, text) }
        return (scope, String(text.dropFirst().drop { $0 == " " }))
    }
}

/// Text prepared once for matching: lowercased scalars and where each word starts. The palette prepares its thousands
/// of titles when it opens, so a keystroke only compares numbers.
public struct PaletteText: Sendable {
    let scalars: [UInt32]
    /// Whether a word starts at each scalar: the first, or one after a space or punctuation.
    let boundary: [Bool]

    public init(_ text: String) {
        var scalars: [UInt32] = [], boundary: [Bool] = []
        scalars.reserveCapacity(text.utf8.count); boundary.reserveCapacity(text.utf8.count)
        var previousIsWord = false
        for scalar in PaletteMatch.fold(text).unicodeScalars {
            let value = scalar.value
            scalars.append(value)
            boundary.append(!previousIsWord)
            previousIsWord = Self.isWordScalar(value)
        }
        self.scalars = scalars; self.boundary = boundary
    }

    /// Letters and digits, cheaply: ASCII by range; anything beyond ASCII is a letter except common spaces and punctuation.
    static func isWordScalar(_ value: UInt32) -> Bool {
        if value < 0x80 { return (0x61...0x7A).contains(value) || (0x30...0x39).contains(value) || (0x41...0x5A).contains(value) }
        switch value {
        case 0xA0, 0xB7, 0x2010...0x2027, 0x2030...0x205E, 0x3000...0x3003, 0x3008...0x3011, 0xFF01...0xFF0F: return false
        default: return true
        }
    }
}

/// How well typed text names a channel, video or command in the ⌘K palette.
public enum PaletteMatch {
    /// Word starts beat substrings, substrings beat scattered letters; nil when the letters don't appear in order.
    /// Long titles contain nearly any scattered letters, so callers ranking videos pass `scattered: false`.
    /// Tiers: 100 the start, 80 a word's start, 60 anywhere, 40 every word in any order, 21–39 scattered letters
    /// (more for letters that start words or follow each other).
    public static func score(_ query: String, in text: String, scattered: Bool = true) -> Int? {
        Query(query).score(in: text, scattered: scattered)
    }

    /// Case and accents aside, as History's filter does: "pokemon" finds "Pokémon", "cafe" "Café".
    static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    public struct Query: Sendable {
        private let q: [UInt32]
        private let words: [[UInt32]]
        private let letters: [UInt32]

        public init(_ query: String) {
            q = PaletteMatch.fold(query).unicodeScalars.map(\.value)
            words = q.split(separator: 0x20).map(Array.init)
            letters = q.filter { $0 != 0x20 }
        }

        public var isEmpty: Bool { letters.isEmpty }

        public func score(in text: String, scattered: Bool = true, wordStarts: Bool = false) -> Int? {
            score(in: PaletteText(text), scattered: scattered, wordStarts: wordStarts)
        }

        /// `wordStarts`: what's typed, or each word of it, has to start a word.
        public func score(in text: PaletteText, scattered: Bool = true, wordStarts: Bool = false) -> Int? {
            guard !letters.isEmpty else { return nil }
            let t = text.scalars
            if let found = Self.find(q, in: t, boundary: text.boundary) {
                if found == 0 { return 100 }
                if text.boundary[found] { return 80 }
                return wordStarts ? nil : 60
            }
            // Every word somewhere, in any order: "hammer restoration power" finds its video.
            if words.count > 1, words.allSatisfy({ word in
                Self.find(word, in: t, boundary: text.boundary).map { !wordStarts || text.boundary[$0] } ?? false
            }) { return 40 }
            guard scattered, !wordStarts else { return nil }
            return scatteredScore(t, text.boundary)
        }

        /// The first place `needle` appears, or with `boundary`, the first at a word start if there is one.
        private static func find(_ needle: [UInt32], in t: [UInt32], boundary: [Bool]?) -> Int? {
            let m = needle.count, n = t.count
            guard m > 0, m <= n else { return nil }
            let first = needle[0]
            var earliest: Int?
            for start in 0...(n - m) where t[start] == first {
                var k = 1
                while k < m && t[start + k] == needle[k] { k += 1 }
                guard k == m else { continue }
                guard let boundary else { return start }
                if boundary[start] { return start }
                if earliest == nil { earliest = start }
            }
            return earliest
        }

        /// Letters in order, two ways: each at the next word start that has it, else the earliest; and simply the earliest.
        /// The better of the two that succeeds: 20, plus 5 per letter starting a word and 2 per letter right after the last.
        private func scatteredScore(_ t: [UInt32], _ boundary: [Bool]) -> Int? {
            func walk(preferWordStarts: Bool) -> Int? {
                var index = 0, starts = 0, adjacent = 0, last = -2
                for letter in letters {
                    var pick = -1, scan = index
                    while scan < t.count {
                        if t[scan] == letter {
                            if pick < 0 { pick = scan }
                            if !preferWordStarts || boundary[scan] { pick = scan; break }
                        }
                        scan += 1
                    }
                    guard pick >= 0 else { return nil }
                    if boundary[pick] { starts += 1 }
                    if pick == last + 1 { adjacent += 1 }
                    last = pick; index = pick + 1
                }
                return 21 + min(18, 5 * starts + 2 * adjacent)
            }
            guard let earliest = walk(preferWordStarts: false) else { return nil }
            return max(earliest, walk(preferWordStarts: true) ?? 0)
        }
    }
}

/// One thing the palette can list, prepared for ranking: its texts (a title, a channel name…), each with its own adjustment.
public struct PaletteCandidate: Sendable {
    public struct Field: Sendable {
        public let text: PaletteText
        public let adjust: Int
        /// Off for long texts such as video titles, which contain nearly any scattered letters.
        public let scattered: Bool
        /// For commands among everything else: Return runs one, so only a word it starts with will do.
        public let wordStarts: Bool
        public init(_ text: String, adjust: Int = 0, scattered: Bool = true, wordStarts: Bool = false) {
            self.text = PaletteText(text); self.adjust = adjust; self.scattered = scattered; self.wordStarts = wordStarts
        }
    }

    public let fields: [Field]
    /// Kind's weight: commands and channels outrank a video that matches as well.
    public let bias: Int
    /// 0 for the most recently used; nil when not recent.
    public let recency: Int?

    public init(fields: [Field], bias: Int = 0, recency: Int? = nil) {
        self.fields = fields; self.bias = bias; self.recency = recency
    }
}

/// Ordering the palette's candidates for a query. Pure, and fast enough to run on every keystroke over thousands.
public enum PaletteRanking {
    /// What recent use adds: 12 for the last one, two less for each before it, nothing past the sixth.
    /// Less than a tier's 20, so recency reorders within a tier and lifts a recent item over a slightly better match only.
    public static func recencyBoost(_ rank: Int?) -> Int {
        guard let rank, rank >= 0 else { return 0 }
        return max(0, 12 - 2 * rank)
    }

    public static func score(_ query: PaletteMatch.Query, _ candidate: PaletteCandidate) -> Int? {
        var best: Int?
        for field in candidate.fields {
            if let value = query.score(in: field.text, scattered: field.scattered, wordStarts: field.wordStarts).map({ $0 + field.adjust }), value > (best ?? .min) { best = value }
        }
        return best.map { $0 + candidate.bias + recencyBoost(candidate.recency) }
    }

    /// The best `limit` matches, best first; equal scores keep the candidates' order.
    public static func rank(_ query: PaletteMatch.Query, _ candidates: [PaletteCandidate], limit: Int) -> [(index: Int, score: Int)] {
        guard !query.isEmpty, limit > 0 else { return [] }
        var matched: [(index: Int, score: Int)] = []
        for (index, candidate) in candidates.enumerated() {
            if let value = score(query, candidate) { matched.append((index, value)) }
        }
        matched.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
        return Array(matched.prefix(limit))
    }
}

/// What was last used from the palette, newest first, remembered across launches: commands and channels by ID.
public struct PaletteRecents: Codable, Equatable, Sendable {
    public static let limit = 8
    public private(set) var commands: [String] = []
    public private(set) var channels: [String] = []

    public init(commands: [String] = [], channels: [String] = []) {
        self.commands = Array(commands.prefix(Self.limit)); self.channels = Array(channels.prefix(Self.limit))
    }

    public mutating func used(command id: String) { Self.push(id, onto: &commands) }
    public mutating func used(channel id: String) { Self.push(id, onto: &channels) }
    public func rank(command id: String) -> Int? { commands.firstIndex(of: id) }
    public func rank(channel id: String) -> Int? { channels.firstIndex(of: id) }

    private static func push(_ id: String, onto list: inout [String]) {
        guard !id.isEmpty else { return }
        list.removeAll { $0 == id }
        list.insert(id, at: 0)
        if list.count > limit { list.removeLast(list.count - limit) }
    }
}
