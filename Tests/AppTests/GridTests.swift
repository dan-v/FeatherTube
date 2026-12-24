import AppKit
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// The grid in a real scroll view, in a window that is never shown.
@MainActor final class GridStage {
    let window: NSWindow, scroll = NSScrollView(), grid: GridView
    /// Asked for as cards arrive and ahead of them; every picture is one flat colour.
    final class Asked { var loads: [URL] = [], ahead: [[URL]] = [] }
    let asked = Asked(), drawings = CardDrawings()
    static let flat: CGImage = {
        let context = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        context.setFillColor(CGColor(red: 0.9, green: 0.7, blue: 0.2, alpha: 1)); context.fill(CGRect(x: 0, y: 6, width: 8, height: 3))   // top left
        return context.makeImage()!
    }()
    init(_ content: GridContent, size: CGSize = CGSize(width: 1040, height: 800), above: CGFloat = 0, cached: Bool = false, app: AppModel? = nil, page: PageMemory? = nil) {
        let asked = asked
        grid = GridView(app: app, page: page, drawings: drawings, pictures: GridPictures(cached: { _, _ in cached ? Self.flat : nil },
                                                                         load: { url, _, _ in asked.loads.append(url); return Self.flat },
                                                                         prefetch: { urls, _ in asked.ahead.append(urls) }))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        scroll.frame = CGRect(origin: .zero, size: size)
        let page = Page(frame: CGRect(x: 0, y: 0, width: size.width, height: above + GridView.layout(content).height))
        grid.frame = CGRect(x: 0, y: above, width: size.width, height: page.frame.height - above)
        page.addSubview(grid); scroll.documentView = page
        window.contentView = scroll
        grid.show(content)
    }
    final class Page: NSView { override var isFlipped: Bool { true } }

    func scroll(to y: CGFloat) { scroll.contentView.scroll(to: CGPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
    var shown: [Int] { grid.cells.keys.sorted() }

    /// What the grid draws at a point: red, green and blue, 0 to 255.
    func color(at point: CGPoint) throws -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -point.x, y: point.y + 1); context.scaleBy(x: 1, y: -1)
            grid.layer?.render(in: context)
        }
        return pixel.prefix(3).map(Int.init)
    }

    static func content(_ counts: [Int], columns: Int = 3, cardWidth: CGFloat = 320) -> GridContent {
        var next = 0
        let sections = counts.enumerated().map { number, count in
            GridContent.Section(title: "Day \(number)", videos: (0..<count).map { _ in defer { next += 1 }; return FeedVideo.sample(next) })
        }
        return GridContent(sections: sections, card: { video in
            GridCard(video: video, words: CardWords(title: video.title, channel: video.channelTitle, facts: ["3 days ago"]))
        }, shape: GridShape(cardWidth: cardWidth), columns: columns)
    }
}

@MainActor @Suite struct GridTests {
    @Test func onlyTheRowsInViewAndOneBeyondHaveCells() {
        let stage = GridStage(GridStage.content([300]))
        // Rows are 276 high (180 + 64, 32 between): 800 pt shows three, and one waits below.
        #expect(stage.shown == Array(0..<12))
        stage.scroll(to: 276 * 50)
        #expect(stage.shown == Array(49 * 3..<54 * 3))
        for (index, cell) in stage.grid.cells {
            #expect(cell.card?.video.id == stage.grid.videos[index].id)
            #expect(cell.root.frame == stage.grid.layoutMap.frame(index))
        }
    }

    @Test func scrollingTheWholeFeedMakesNoMoreCellsThanAScreenNeeds() {
        let stage = GridStage(GridStage.content([300]))
        for y in stride(from: 0, to: stage.grid.frame.height - 800, by: 90) { stage.scroll(to: y) }
        #expect((stage.grid.layer?.sublayers?.count ?? 0) <= 18)
    }

    @Test func picturesAreFetchedAheadInTheDirectionOfTravel() throws {
        let stage = GridStage(GridStage.content([300]))
        stage.scroll(to: 276 * 50)
        #expect(stage.asked.ahead.last?.first?.path().contains(stage.grid.videos[54 * 3].id) == true)
        stage.scroll(to: 276 * 40)
        #expect(stage.asked.ahead.last?.first?.path().contains(stage.grid.videos[36 * 3].id) == true)
        let batches = stage.asked.ahead.count
        stage.scroll(to: 276 * 40 + 5); stage.scroll(to: 276 * 40 + 9)
        #expect(stage.asked.ahead.count == batches, "nothing to do until another row comes")
    }

    @Test func aPictureThatArrivesGoesToTheCardThatWantsIt() async throws {
        let stage = GridStage(GridStage.content([3]))
        let cell = try #require(stage.grid.cells[0])
        #expect(cell.picture.contents == nil)
        await until({ cell.picture.contents != nil })
        stage.grid.show(GridStage.content([0]))
        #expect(cell.picture.contents == nil && cell.card == nil)
    }

    /// Pictures by the video they're of, each arriving when the test says.
    @MainActor final class Late {
        var waiting: [String: CheckedContinuation<CGImage?, Never>] = [:]
        func picture(_ url: URL) async -> CGImage? { await withCheckedContinuation { waiting[url.path()] = $0 } }
        func arrive(_ n: Int, _ image: CGImage) { waiting.first { $0.key.contains(FeedVideo.sample(n).id) }?.value.resume(returning: image) }
    }
    /// Scrolled fast, a card shows another video before the first one's picture has come.
    @Test func aPictureThatComesTooLateIsntPutOnTheNextVideo() async throws {
        let late = Late(), look = try #require(NSAppearance(named: .darkAqua))
        let cell = GridCell(pictures: GridPictures(cached: { _, _ in nil }, load: { url, _, _ in await late.picture(url) }, prefetch: { _, _ in }))
        let ink = CardInk(appearance: look, scale: 1), paint = GridPaint(appearance: look, scale: 1), drawings = CardDrawings()
        for n in 1...2 {
            if n == 2 { cell.clear() }
            cell.show(GridCard(video: .sample(n), words: CardWords(title: "\(n)")), shape: GridShape(cardWidth: 320), ink: ink, paint: paint, drawings: drawings)
            await until({ late.waiting.count == n })
        }
        let others = try #require(GridStage.flat.cropping(to: CGRect(x: 0, y: 0, width: 4, height: 4)))
        func shown() -> CGFloat { cell.picture.contents.map { CGFloat(($0 as! CGImage).width) } ?? 0 }
        late.arrive(2, GridStage.flat)
        await until({ shown() == 16 })
        late.arrive(1, others)
        try await Task.sleep(for: .milliseconds(50))
        #expect(shown() == 16)
    }

    /// Drawing them as a row scrolls in is what made it stutter.
    @Test func wordsAreDrawnBeforeTheirRowComes() async throws {
        let stage = GridStage(GridStage.content([300])), content = stage.grid.content, ink = try #require(stage.grid.ink)
        func ready(_ index: Int) -> Bool { stage.drawings.isReady(content.card(stage.grid.videos[index]).words, width: content.shape.textWidth, ink: ink) }
        #expect(stage.shown == Array(0..<12))
        await until({ (12..<21).allSatisfy(ready) }, "a screen further down")
        #expect(!ready(30))
        stage.scroll(to: 276 * 50); stage.scroll(to: 276 * 49)
        let top = try #require(stage.shown.first)
        await until({ (top - 9..<top).allSatisfy(ready) }, "and up, going up")
    }

    @Test func aVideoThatMovesKeepsItsCell() throws {
        let stage = GridStage(GridStage.content([9]))
        let third = try #require(stage.grid.cells[2])
        var fewer = stage.grid.content
        fewer.sections[0].videos.removeFirst()
        stage.grid.show(fewer)
        #expect(stage.grid.cells[1] === third)
        #expect(third.root.frame == stage.grid.layoutMap.frame(1))
        #expect(stage.shown == Array(0..<8))
    }

    @Test func whatsAboveTheGridScrollsItIntoView() {
        let stage = GridStage(GridStage.content([30]), above: 5000)
        #expect(stage.shown.isEmpty)
        stage.scroll(to: 5000)
        #expect(stage.shown == Array(0..<12))
    }

    @Test func contentAndAppearanceCanComeBeforeAWindow() {
        let grid = GridView(drawings: CardDrawings(), pictures: GridPictures(cached: { _, _ in nil }, load: { _, _, _ in nil }, prefetch: { _, _ in }))
        grid.show(GridStage.content([30]))
        grid.appearance = NSAppearance(named: .aqua)
        #expect(grid.cells.isEmpty)
    }

    @Test func anEmptyPageAndAShorterOneLeaveNothingBehind() {
        let stage = GridStage(GridStage.content([30]))
        stage.grid.show(GridStage.content([0]))
        #expect(stage.shown.isEmpty)
        stage.grid.show(GridStage.content([2, 0, 1]))
        #expect(stage.shown == [0, 1, 2])
    }

    @Test func aPlaylistIsNumberedRows() throws {
        var content = GridStage.content([200], columns: 1)
        let card = content.card
        content.shape = GridShape(rowWidth: 990)
        content.card = { video in
            var made = card(video); made.number = Int(video.id.suffix(3))! + 1; made.words.avatar = false
            if made.number == 2 { made.status.progress = 1 }
            if made.number == 3 { made.video = FeedVideo(id: video.id, title: video.title, channelID: "", channelTitle: "", duration: nil, timestamp: nil, live: true) }
            return made
        }
        let stage = GridStage(content, cached: true)
        #expect(stage.grid.layoutMap.frame(1) == CGRect(x: 0, y: 92, width: LibraryList.width, height: 88))
        #expect(stage.grid.pictureFrame(1) == CGRect(x: 48, y: 100, width: 128, height: 72))
        #expect(stage.shown == Array(0..<10))
        try picture(of: stage, "rows")
    }

    @Test func besideAVideoThePictureIsBesideItsWords() throws {
        let app = AppModel.quiet()
        let videos = (0..<30).map { FeedVideo.sample($0) }
        let stage = GridStage(RelatedGrid.content(videos, shape: GridShape(besideWidth: 360), columns: 1, app: app), size: CGSize(width: 360, height: 800), cached: true, app: app)
        #expect(stage.grid.layoutMap.frame(1) == CGRect(x: 0, y: 106, width: 360, height: 90))
        #expect(stage.grid.pictureFrame(1) == CGRect(x: 0, y: 106, width: 160, height: 90))
        let cell = try #require(stage.grid.cells[0])
        #expect(cell.channelFrame?.minX == 172, "the channel's name is beside the picture, with no avatar before it")
        #expect(stage.grid.ring == nil)
        try picture(of: stage, "beside")
    }

    @Test func splitWordsHaveOneMoreLine() throws {
        let ink = CardInk(appearance: try #require(NSAppearance(named: .aqua)), scale: 2)
        var words = CardWords(title: "A title", channel: "A channel with a rather long name", facts: ["12K views", "3 days ago"], avatar: false)
        let together = try #require(CardText.draw(words, width: 180, ink: ink))
        words.split = true
        let split = try #require(CardText.draw(words, width: 180, ink: ink))
        #expect(split.image.height == together.image.height + 40 && split.metaTop == together.metaTop)
        #expect(split.channelWidth > together.channelWidth, "the name no longer gives way to the facts")
    }

    @Test func aCardWithEverythingOnIt() throws {
        let stage = GridStage(GridStage.content([4, 5]), cached: true)
        var content = stage.grid.content
        let plain = content.card
        content.card = { video in
            var card = plain(video)
            if video.id == FeedVideo.sample(1).id { card.more = 4; card.words.queued = true; card.words.members = true }
            if video.id == FeedVideo.sample(2).id { card.status.progress = 0.4 }
            if video.id == FeedVideo.sample(3).id { card.picked = true }
            return card
        }
        stage.grid.show(content)
        #expect(stage.grid.cells[1]?.moreFrame != nil && stage.grid.cells[0]?.moreFrame == nil)
        try picture(of: stage, "cards")
    }

    /// With GRID_PNG set to a folder, what the grid draws, to look at.
    func picture(of stage: GridStage, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["GRID_PNG"] else { return }
        let context = try #require(CGContext(data: nil, width: 2080, height: 1600, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.106, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 2080, height: 1600))
        context.translateBy(x: 0, y: 1600); context.scaleBy(x: 2, y: -2)
        stage.grid.layer?.render(in: context)
        try NSBitmapImageRep(cgImage: #require(context.makeImage())).representation(using: .png, properties: [:])?
            .write(to: URL(filePath: folder).appending(path: "grid-\(name).png"))
    }
}

/// Clicks, keys and hover, on a grid with an app behind it.
@MainActor @Suite struct GridPointerTests {
    let app = AppModel.quiet(), page = PageMemory()
    func stage(_ counts: [Int] = [30], above: CGFloat = 0, change: (inout GridContent) -> Void = { _ in }) -> GridStage {
        var content = GridStage.content(counts); change(&content)
        return GridStage(content, above: above, cached: true, app: app, page: page)
    }
    func middle(_ stage: GridStage, _ index: Int) -> CGPoint { let frame = stage.grid.pictureFrame(index); return CGPoint(x: frame.midX, y: frame.midY) }

    @Test func aClickPlaysTheCardItWentDownAndUpOn() throws {
        let stage = stage(), pointer = try #require(stage.grid.pointer)
        pointer.down(at: middle(stage, 1), timestamp: 0); pointer.up(at: middle(stage, 2), command: false)
        #expect(app.playback.currentVideo == nil, "let go on another card")
        pointer.down(at: middle(stage, 1), timestamp: 0); pointer.up(at: middle(stage, 1), command: false)
        #expect(app.playback.currentVideo?.id == stage.grid.videos[1].id)
        app.playback.stop()
    }

    @Test func thePartsOfACard() throws {
        let stage = stage { content in
            let card = content.card
            content.card = { var made = card($0); made.more = 3; return made }
        }
        var expanded: [String] = []
        let pointer = try #require(stage.grid.pointer), frame = stage.grid.layoutMap.frame(0)
        pointer.hooks = GridHooks(expand: { expanded.append($0.id) })
        let badge = CGPoint(x: frame.maxX - 14, y: frame.minY + 14)
        #expect(pointer.part(at: badge)?.part == .more)
        #expect(pointer.part(at: CGPoint(x: frame.minX + 30, y: frame.minY + 180 + 10 + 17 + 8))?.part == .channel)
        #expect(pointer.part(at: CGPoint(x: frame.maxX - 5, y: frame.maxY - 2))?.part == .card)
        #expect(pointer.part(at: CGPoint(x: frame.maxX + 10, y: frame.midY)) == nil, "the gap between two")
        pointer.down(at: badge, timestamp: 0); pointer.up(at: badge, command: false)
        #expect(expanded == [stage.grid.videos[0].id] && app.playback.currentVideo == nil)
    }

    @Test func commandClickStartsPickingAndAClickThenPicks() throws {
        var began: [String] = [], toggled: [String] = []
        let hooks = GridHooks(toggle: { toggled.append($0.id) }, beginPicking: { began.append($0.id) })
        let stage = stage(), pointer = try #require(stage.grid.pointer)
        pointer.hooks = hooks
        pointer.down(at: middle(stage, 4), timestamp: 0); pointer.up(at: middle(stage, 4), command: true)
        #expect(began == [stage.grid.videos[4].id])
        var picking = stage.grid.content; picking.picks = true
        stage.grid.show(picking)
        pointer.down(at: middle(stage, 5), timestamp: 0); pointer.up(at: middle(stage, 5), command: false)
        #expect(toggled == [stage.grid.videos[5].id] && app.playback.currentVideo == nil)
    }

    @Test func aDragTakesEverythingPickedWhenItStartsOnOneOfThem() throws {
        let stage = stage(), pointer = try #require(stage.grid.pointer), videos = stage.grid.videos
        pointer.hooks = GridHooks(picked: { [videos[1], videos[2]] })
        pointer.down(at: middle(stage, 1), timestamp: 0)
        #expect(pointer.dragged(to: CGPoint(x: middle(stage, 1).x + 2, y: middle(stage, 1).y)) == nil, "not far enough to be a drag")
        #expect(pointer.dragged(to: CGPoint(x: middle(stage, 1).x + 9, y: middle(stage, 1).y))?.map(\.id) == [videos[1].id, videos[2].id])
        pointer.up(at: middle(stage, 1), command: false)
        #expect(app.playback.currentVideo == nil, "a drag isn't a click")
        pointer.down(at: middle(stage, 5), timestamp: 0)
        #expect(pointer.dragged(to: CGPoint(x: middle(stage, 5).x + 9, y: middle(stage, 5).y))?.map(\.id) == [videos[5].id])
    }

    @Test func hoverFollowsItsVideoAndEndsWithAScroll() throws {
        let stage = stage(), pointer = try #require(stage.grid.pointer)
        pointer.moved(to: middle(stage, 2))
        #expect(app.hoveredCard == stage.grid.videos[2].id)
        var fewer = stage.grid.content; let gone = fewer.sections[0].videos.remove(at: 2)
        stage.grid.show(fewer)
        #expect(app.hoveredCard == nil, "\(gone.id) has left")
        pointer.moved(to: middle(stage, 2))
        stage.scroll(to: 40)
        #expect(app.hoveredCard == nil)
    }

    @Test func theRingScrollsOnlyAsFarAsItMust() async throws {
        let stage = stage([300]), videos = stage.grid.videos
        app.ringed = videos[1].id
        await until({ stage.grid.layer?.sublayers?.contains { $0.zPosition == 6 && !$0.isHidden } == true })
        #expect(stage.grid.pageOffset == 0)
        app.ringed = videos[9].id   // the fourth row, below the fold: its bottom edge and 12 more
        let target = stage.grid.layoutMap.frame(9).maxY + 12 - 800
        await until({ abs(stage.grid.pageOffset - target) < 1 }, "it goes to where the row just shows")
    }

    /// Rows are 276 high, after the 200 pt of the page's own header.
    @Test func theArrowsStartWithWhatIsInView() throws {
        let stage = stage([300], above: 200), ring = try #require(stage.grid.ring)
        func ringed() -> Int? { app.ringed.flatMap(stage.grid.index(of:)) }
        stage.scroll(to: 90)
        ring.move(.right)
        #expect(ringed() == 0 && stage.grid.pageOffset == 90, "its first card, while that's whole")

        stage.scroll(to: 200 + 276 * 20 + 33)
        ring.move(.up)
        #expect(ringed() == 63 && stage.grid.pageOffset == 200 + 276 * 20 + 33, "the first whole row, and the page stays")
        ring.move(.right); ring.move(.down)
        #expect(ringed() == 67, "from there it's from card to card")
        // The ring put away: on from where it was, or not if that has gone out of view.
        app.ringed = nil
        ring.move(.left)
        #expect(ringed() == 66)
        stage.scroll(to: 200 + 276 * 50)
        ring.move(.down)
        #expect(ringed() == 150)
    }

    @Test func aKeyActsOnlyOnACardYouCanSee() throws {
        let stage = stage([300]), ring = try #require(stage.grid.ring)
        ring.put(on: 1)
        #expect(ring.card?.id == stage.grid.videos[1].id)
        stage.scroll(to: 276 * 10)
        #expect(ring.card == nil && app.ringed != nil)
        stage.scroll(to: 0)
        #expect(ring.card?.id == stage.grid.videos[1].id)
    }

    /// The page glides after the ring, and a key held down moves on before it's there.
    @Test func whatCountsAsInViewIsWhereThePageIsGoing() throws {
        let stage = stage([300]), ring = try #require(stage.grid.ring)
        ring.put(on: 6)
        stage.scroll(to: 0)
        page.ring = .init(card: stage.grid.videos[15].id, index: 15)   // the sixth row, two below what shows
        stage.grid.glides(to: 276 * 5 + 244 + 12 - 800)
        ring.move(.down)
        let there: CGFloat = 276 * 6 + 244 + 12 - 800
        #expect(app.ringed == stage.grid.videos[18].id && stage.grid.pageOffset == there)
    }

    @Test func aDismissedCardHandsTheArrowsToTheNext() async throws {
        let stage = stage([30]), ring = try #require(stage.grid.ring), videos = stage.grid.videos
        func dismiss(_ index: Int) {
            ring.leave(videos[index].id)
            stage.grid.show({ var content = stage.grid.content; content.sections[0].videos.removeAll { $0.id == videos[index].id }; return content }())
        }
        ring.put(on: 4)
        dismiss(4)
        #expect(app.ringed == videos[5].id && page.ring == .init(card: videos[5].id, index: 4))
        dismiss(2)
        #expect(app.ringed == videos[5].id && page.ring?.index == 3, "another one leaves it be")
        // Gone some other way, the one in its place is next, whichever arrow it is.
        stage.grid.show({ var content = stage.grid.content; content.sections[0].videos.removeAll { $0.id == videos[5].id }; return content }())
        ring.move(.right)
        #expect(app.ringed == videos[6].id)
        // From the pointer, with no ring anywhere: the arrows start there, unseen.
        app.ringed = nil; page.ring = nil
        dismiss(8)
        #expect(app.ringed == nil && page.ring?.card == videos[9].id)
    }

    @Test func aClickedCardIsWhereTheArrowsGoOnFrom() throws {
        let stage = stage([30]), pointer = try #require(stage.grid.pointer), ring = try #require(stage.grid.ring)
        ring.put(on: 0)
        pointer.down(at: middle(stage, 4), timestamp: 0); pointer.up(at: middle(stage, 4), command: false)
        #expect(app.ringed == nil && page.ring?.index == 4)
        // What Up Next plays after it isn't on this page, or where you were.
        app.play(.sample(900))
        ring.move(.right)
        #expect(app.ringed == stage.grid.videos[5].id)
        app.playback.stop()
    }

    /// A playlist's pictures are small and less round than a card's.
    @Test func theRingIsAsRoundAsThePictureItIsAround() throws {
        for (shape, radius) in [(GridShape(cardWidth: 320), Radius.card), (GridShape(rowWidth: 990), Radius.control)] {
            let stage = stage { $0.shape = shape }
            stage.grid.ring?.put(on: 0)
            let ring = try #require(stage.grid.layer?.sublayers?.first { $0.zPosition == 6 && !$0.isHidden })
            #expect(ring.cornerRadius == radius + 4 && ring.frame.minX == stage.grid.pictureFrame(0).minX - 4)
        }
    }

    @Test func aHeadingCoversCardsButNotTheRingOfTheRowUnderIt() async throws {
        let stage = stage([6, 30]), paint = try #require(stage.grid.paint)
        func near(_ point: CGPoint, _ color: CGColor) throws -> Bool {
            let wanted = try #require(color.components).prefix(3).map { Int(($0 * 255).rounded()) }
            return zip(try stage.color(at: point), wanted).allSatisfy { abs($0 - $1) <= 8 }
        }
        app.ringed = stage.grid.videos[1].id
        await until({ stage.grid.layer?.sublayers?.contains { $0.zPosition == 6 && !$0.isHidden } == true })
        let ring = GridPaint.ringFrame(around: stage.grid.pictureFrame(1))
        #expect(try near(CGPoint(x: ring.midX, y: ring.maxY - 1), paint.ring) && near(CGPoint(x: ring.midX, y: ring.minY + 1), paint.ring), "whole, its top edge too")
        let picture = middle(stage, 2)
        #expect(try !near(picture, paint.canvas))
        stage.scroll(to: picture.y - 10)
        #expect(try near(picture, paint.canvas), "the heading now passes over it")
    }

    @Test func aPlaceIsAVideoAndHowFarPastItYouWere() {
        let first = stage([300], above: 200)
        #expect(first.grid.place == nil)
        first.scroll(to: 200 + 276 * 20 + 33)
        let place = first.grid.place
        #expect(place == ScrollPlace(video: first.grid.videos[60].id, past: 33))
        // Two new videos above, and another number of columns.
        let later = stage([300], above: 200) { content in
            content.sections[0].videos.insert(contentsOf: [.sample(900), .sample(901)], at: 0)
            content.columns = 2
        }
        var arrived = false
        later.grid.go(to: place!) { arrived = true }
        #expect(arrived && later.grid.place == place)
        later.grid.go(to: ScrollPlace(video: "gone", past: 0)) { arrived = false }
        #expect(!arrived, "a video that has gone still counts as settled")
    }

    /// SwiftUI can have laid out all of a page by the time it puts it in the window.
    @Test func aPageLaidOutBeforeItIsInTheWindowStillGoesToItsPlace() {
        let stage = stage([300]), place = ScrollPlace(video: stage.grid.videos[60].id, past: 33)
        stage.window.contentView = NSView()
        var arrived = false
        stage.grid.go(to: place) { arrived = true }
        stage.scroll.layoutSubtreeIfNeeded()
        #expect(!arrived)
        stage.window.contentView = stage.scroll
        stage.scroll.layoutSubtreeIfNeeded()
        #expect(arrived && stage.grid.place == place)
    }

    @Test func aReflowKeepsYourPlaceAndComesBackToIt() {
        let stage = stage([300]), page = stage.grid.superview!
        func columns(_ count: Int) {
            var content = stage.grid.content
            content.columns = count
            page.setFrameSize(NSSize(width: 1040, height: GridView.layout(content).height)); stage.grid.setFrameSize(page.frame.size)
            stage.grid.show(content)
        }
        stage.scroll(to: 276 * 20 + 33)
        let before = stage.scroll.contentView.bounds.minY
        columns(2)
        // The 61st video is in the 31st row of two.
        let there: CGFloat = 276 * 30 + 33
        #expect(stage.scroll.contentView.bounds.minY == there)
        columns(4)
        columns(3)
        #expect(stage.scroll.contentView.bounds.minY == before)
        stage.scroll(to: 276 * 10)
        columns(2)
        #expect(stage.grid.place?.video == stage.grid.videos[30].id, "scrolling since then makes a new place")
    }

    @Test func pagingKeepsALittleOfTheLastPage() async {
        let stage = stage([300])
        stage.grid.turn(.down)
        await until({ abs(stage.grid.pageOffset - 760) < 1 })
        stage.grid.turn(.end)
        #expect(stage.grid.endInView && stage.grid.cells[299] != nil)
        stage.grid.turn(.top)
        #expect(stage.grid.pageOffset == 0)
    }

    @Test func aPullFromTheTopRefreshesOnce() {
        // Only a trackpad can pull a scroll view past its end, so the offsets are the test's.
        let scroll = NSScrollView(), pull = PullGesture()
        var offset: CGFloat = 0, refreshes = 0
        pull.watch(scroll, offset: { offset }, pulled: { refreshes += 1 })
        func live(from: CGFloat, through: [CGFloat]) {
            offset = from
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            for y in through { offset = y; NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll) }
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        }
        live(from: 0, through: [-20, -40, 0])
        #expect(refreshes == 0, "not far enough")
        live(from: 500, through: [100, -80, 0])
        #expect(refreshes == 0, "a flick that arrives at the top and bounces")
        live(from: 0, through: [-40, -70, -90, -30, -80, 0])
        #expect(refreshes == 1)
    }

    @Test func everyCardIsAnElementWhereverItIs() throws {
        let stage = stage([300])
        let cards = try #require(stage.grid.accessibilityChildren()?.compactMap { $0 as? GridCardElement })
        #expect(cards.count == 300)
        let length = Duration.seconds(600).formatted(.units(width: .wide))   // in the language of the Mac the tests run on
        #expect(cards[7].accessibilityLabel() == "Video 7, Channel 1, \(length), 3 days ago")
        #expect(cards[250].accessibilityFrame().size == CGSize(width: 320, height: 244))
        #expect(cards[7].accessibilityCustomActions()?.map(\.name).prefix(2) == ["Play Next", "Add to Up Next"])
        cards[250].setAccessibilityFocused(true)
        #expect(app.ringed == stage.grid.videos[250].id && stage.shown.contains(250) && cards[250].isAccessibilityFocused())
        #expect(cards[7].accessibilityPerformPress() && app.playback.currentVideo?.id == stage.grid.videos[7].id)
        app.playback.stop()
    }

    /// By the menu, VoiceOver and ⌘K alike: only where the card would go. Its key is in `FeedScreenTests`.
    @Test(arguments: FeedListingTests.feeds + FeedListingTests.own + [.search()]) func dismissIsOfferedWhereTheCardWouldGo(route: Route) throws {
        app.library.selection = route
        let stage = stage(), video = stage.grid.videos[0], goes = FeedListingTests.feeds.contains(route)
        app.ringed = video.id
        func offered() -> [Bool] {
            let menu = VideoActions.entries(for: video, app: app).map { if case .button(let title, _, _, _, _) = $0 { title } else { "" } }
            let spoken = GridCardElement(id: video.id, grid: stage.grid).accessibilityCustomActions()?.map(\.name) ?? []
            return [menu, spoken, PaletteLayer.commands(app).map(\.title)].map { $0.contains("Dismiss") }
        }
        #expect(offered() == [goes, goes, goes])
        app.playbackLibrary.dismiss([video.id])
        #expect(offered() == [false, false, false], "it already is")
        app.playbackLibrary.undismiss([video.id])
        // Beside a playing video it goes, whatever page is underneath. ⌘K has the page's card only on the page.
        app.play(.sample(900))
        #expect(offered() == [true, true, false])
        app.playback.stop()
    }

    /// It looked for the ring's card among the videos of a few pages, wherever that was scrolled to.
    @Test func thePaletteActsOnTheRingedCardInSight() {
        let stage = stage([300])
        func play() -> String? { PaletteLayer.commands(app).first { $0.id == "sel:play" }?.title }
        #expect(play() == nil)
        stage.grid.ring?.put(on: 4)
        #expect(app.loadedVideos.isEmpty && play() == "Play “Video 4”")
        stage.scroll(to: 276 * 50)
        #expect(app.ringed == stage.grid.videos[4].id && play() == nil, "nor does any key act on it there")
    }

    @Test func aGridCoveredBySomethingElseIgnoresThePointer() {
        let stage = stage()
        let cover = NSView(frame: stage.scroll.bounds)
        let both = NSView(frame: stage.scroll.bounds)
        stage.window.contentView = both
        both.addSubview(stage.scroll); both.addSubview(cover)
        stage.grid.pointer?.moved(to: middle(stage, 2))
        #expect(app.hoveredCard == nil, "a video plays over the feed, which stays where it was")
        cover.isHidden = true
        stage.grid.pointer?.moved(to: middle(stage, 2))
        #expect(app.hoveredCard == stage.grid.videos[2].id)
    }

    @Test func nothingIsLeftWhenThePageGoes() {
        let stage = stage()
        stage.grid.pointer?.moved(to: middle(stage, 2))
        stage.grid.end()
        #expect(app.hoveredCard == nil && stage.shown.isEmpty)
    }
}
