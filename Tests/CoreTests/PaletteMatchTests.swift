import Testing
import TubeCore

@Suite struct PaletteMatchTests {
    @Test func paletteMatch() {
        #expect(PaletteMatch.score("hank", in: "Hank Green") == 100, "A name's start ranks first")
        #expect(PaletteMatch.score("green", in: "Hank Green") == 80, "Then a word start")
        #expect(PaletteMatch.score("pokemon", in: "Pokémon Presents") == 100 && PaletteMatch.score("café", in: "Cafe Racer") == 100, "Accents aside")
        #expect(PaletteMatch.score("ree", in: "Hank Green") == 60, "Then any substring")
        #expect(PaletteMatch.score("release", in: "Pre-release build") == 80, "Punctuation starts a word too")
        #expect(PaletteMatch.score("hank", in: "[1663] Picking The Smart Lock’s Hidden Keyway", scattered: false) == nil,
                     "A long title doesn't match letters strewn across it")
        #expect(PaletteMatch.score("restoration hammer", in: "Power Hammer Restoration Part 14", scattered: false) == 40, "Every word, in any order, even in a long title")
        #expect(PaletteMatch.score("hammer lathe", in: "Power Hammer Restoration Part 14", scattered: false) == nil, "But every word")
        #expect(PaletteMatch.score("gh", in: "Hank Green") == nil && PaletteMatch.score("", in: "Home") == nil)
        #expect(PaletteMatch.score("   ", in: "Home") == nil, "Spaces alone match nothing")

        // Scattered letters: below every whole-text tier, better on word starts and runs.
        let initials = PaletteMatch.score("hg", in: "Hank Green")!, inside = PaletteMatch.score("ae", in: "Hank Green")!
        #expect((21...39).contains(initials) && (21...39).contains(inside), "Scattered letters stay under the every-word tier")
        #expect(initials > inside, "Letters that start words beat letters inside them")
        #expect(PaletteMatch.score("wl", in: "Watch Later")! > PaletteMatch.score("wl", in: "Wheel")!, "W·L as initials beats w and l inside a word")
        #expect(PaletteMatch.score("sdv", in: "Show Dismissed Videos")! == 21 + 15, "Three initials")
        #expect(PaletteMatch.score("shdi", in: "Show Dismissed Videos")! > PaletteMatch.score("shdi", in: "Shoddily")!, "A run plus a word start beats letters strewn in one word")
        // Preferring a later word start must not lose a match the earliest letters make.
        #expect(PaletteMatch.score("aba", in: "abxa") != nil)
        #expect(PaletteMatch.score("ab", in: "a b") != nil && PaletteMatch.score("ba", in: "ab") == nil, "Order still matters")
        #expect(PaletteMatch.score("café", in: "Le Café du Coin") == 80 && PaletteMatch.score("東京", in: "東京の夜") == 100, "Beyond ASCII")
        #expect(PaletteMatch.score("night", in: "“Night” — live") == 80, "Curly quotes are punctuation")

        // Prepared text answers the same as a string.
        let prepared = PaletteText("Power Hammer Restoration Part 14"), query = PaletteMatch.Query("hammer")
        #expect(query.score(in: prepared) == query.score(in: "Power Hammer Restoration Part 14"))

    }

    /// Commands among everything else: Return runs one, so "cars" isn't Larger Cards.
    @Test func aCommandNeedsTheStartOfAWord() {
        func score(_ query: String, _ title: String) -> Int? { PaletteMatch.Query(query).score(in: PaletteText(title), wordStarts: true) }
        #expect(score("cars", "Larger Cards") == nil && score("lay", "Play") == nil && score("ear ext", "Clear Up Next") == nil)
        #expect(score("card", "Larger Cards") == 80 && score("larger", "Larger Cards") == 100 && score("next clear", "Clear Up Next") == 40)
    }

    @Test func paletteScopes() {
        #expect(PaletteScope.parse(">refresh") == (.commands, "refresh"))
        #expect(PaletteScope.parse("> refresh") == (.commands, "refresh"), "The space after a prefix is optional")
        #expect(PaletteScope.parse("@hank") == (.channels, "hank"))
        #expect(PaletteScope.parse("@") == (.channels, ""), "A lone prefix scopes an empty query")
        #expect(PaletteScope.parse("#swift") == (nil, "#swift"), "# no longer scopes (it was the account's playlists)")
        #expect(PaletteScope.parse("?swift concurrency") == (.youtube, "swift concurrency"))
        #expect(PaletteScope.parse("what?") == (nil, "what?") && PaletteScope.parse("hank") == (nil, "hank"), "Only as the first character")
        #expect(PaletteScope.parse("") == (nil, ""))
        #expect(PaletteScope.allCases.map(\.name) == ["Commands", "Channels", "Search YouTube"])
    }

    @Test func paletteRanking() {
        let candidates = [
            PaletteCandidate(fields: [.init("Watch Later")], bias: 10),
            PaletteCandidate(fields: [.init("Wheel restoration, part 3", scattered: false), .init("Wheel Guy", adjust: -20, scattered: false)]),
            PaletteCandidate(fields: [.init("Later with Jools", scattered: false)]),
            PaletteCandidate(fields: [.init("Building a lathe", scattered: false)], recency: 0),
            PaletteCandidate(fields: [.init("Lathe basics", scattered: false)])
        ]
        let ranked = PaletteRanking.rank(.init("later"), candidates, limit: 10)
        #expect(ranked.map(\.index) == [2, 0], "A title's start (100) beats a command's word start (80 + 10); nothing else matches")
        #expect(ranked.map(\.score) == [100, 90])
        // A video matching through its channel scores 20 less than through its title.
        #expect(PaletteRanking.rank(.init("guy"), candidates, limit: 10).map(\.score) == [60], "Channel word start, less 20")
        // Recency lifts within a tier: "lathe" is a word start in both; the recent one leads despite coming later than nothing.
        let lathe = PaletteRanking.rank(.init("lathe"), candidates, limit: 10)
        #expect(lathe.map(\.index) == [4, 3] && lathe[0].score == 100 && lathe[1].score == 80 + 12,
                     "A start beats a recent word start by more than recency adds")
        #expect(PaletteRanking.rank(.init("basics"), candidates, limit: 0).isEmpty && PaletteRanking.rank(.init(""), candidates, limit: 5).isEmpty)
        #expect(PaletteRanking.rank(.init("a"), candidates, limit: 2).count == 2, "At most the limit")
        // Ties keep the candidates' order.
        let twins = [PaletteCandidate(fields: [.init("Alpha one")]), PaletteCandidate(fields: [.init("Alpha two")])]
        #expect(PaletteRanking.rank(.init("alpha"), twins, limit: 5).map(\.index) == [0, 1])
        #expect((0...7).map(PaletteRanking.recencyBoost) == [12, 10, 8, 6, 4, 2, 0, 0] && PaletteRanking.recencyBoost(nil) == 0)
    }

    @Test func paletteRecents() {
        var recents = PaletteRecents()
        recents.used(command: "cmd:Refresh"); recents.used(command: "cmd:Latest"); recents.used(command: "cmd:Refresh")
        #expect(recents.commands == ["cmd:Refresh", "cmd:Latest"], "Newest first, no repeats")
        #expect(recents.rank(command: "cmd:Latest") == 1 && recents.rank(command: "cmd:Home") == nil)
        for index in 0..<20 { recents.used(channel: "UC\(index)") }
        #expect(recents.channels.count == PaletteRecents.limit && recents.channels.first == "UC19", "Bounded")
        recents.used(channel: "")
        #expect(recents.channels.first == "UC19", "An empty ID isn't remembered")
        #expect(PaletteRecents(commands: Array(repeating: "x", count: 20)).commands.count == PaletteRecents.limit, "Decoded or made, still bounded")
    }
}
