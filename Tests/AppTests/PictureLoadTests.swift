import AppKit
import ImageIO
import Synchronization
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

/// How long a picture is asked for: until it comes, its card has gone, or the host says there is none.
@MainActor @Suite struct PictureLoadTests {
    /// YouTube's picture hosts. An address gives its answers in turn, the last one for good: a status, or nil for a dropped connection.
    /// With 200 comes a picture; with -200, a 200 too, a web page.
    final class Host: URLProtocol, @unchecked Sendable {
        private static let state = Mutex<(answers: [URL: [Int?]], asked: [URL: Int])>(([:], [:]))
        static func address(_ answers: Int?..., on host: String = "i.ytimg.com") -> URL { address(answers, on: host) }
        static func address(_ answers: [Int?], on host: String = "i.ytimg.com") -> URL {
            let url = URL(string: "https://\(host)/\(UUID()).jpg")!
            state.withLock { $0.answers[url] = answers }
            return url
        }
        static func asked(_ url: URL) -> Int { state.withLock { $0.asked[url] ?? 0 } }

        private static let picture: Data = {
            let drawn = CGContext(data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
            let data = NSMutableData(), file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(file, drawn, nil); CGImageDestinationFinalize(file)
            return data as Data
        }()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let url = request.url!
            let status = Self.state.withLock { state -> Int? in
                state.asked[url, default: 0] += 1
                guard let answers = state.answers[url], let next = answers.first else { return nil }
                if answers.count > 1 { state.answers[url]?.removeFirst() }
                return next
            }
            guard let status else { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: abs(status), httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: status == 200 ? Self.picture : Data("<html>".utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    /// Time that passes when a test says so, and what was waited between two tries. A thousand waits are for ever.
    final class Clock: Sendable {
        private let state = Mutex<(now: Date, waits: [Duration])>((Date(), []))
        var now: Date { state.withLock { $0.now } }
        var waits: [Duration] { state.withLock { $0.waits } }
        func pass(minutes: Double) { state.withLock { $0.now += minutes * 60 } }
        func wait(_ time: Duration) async throws {
            let count = state.withLock { $0.waits.append(time); return $0.waits.count }
            if count == 1000 { throw Refused() }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    let clock = Clock(), store: ArtworkStore
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Host.self]
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        store = ArtworkStore(session: URLSession(configuration: configuration), now: { [clock] in clock.now })
    }
    private func load(_ url: URL, else fallback: URL? = nil) async -> CGImage? {
        await loadPicture(url, fallback: fallback, pixels: 64, from: store, pause: { [clock] in try await clock.wait($0) })
    }

    @Test func oneThatFailsForNowIsAskedForUntilItComes() async {
        let url = Host.address(nil, 503, 429, nil, 200), other = Host.address(nil)
        #expect(await load(url, else: other) != nil)
        #expect(Host.asked(url) == 5 && Host.asked(other) == 4)
        #expect(clock.waits == [.milliseconds(600), .milliseconds(1200), .milliseconds(2400), .milliseconds(4800)])
    }

    @Test func itsNeverLeftForMoreThanAMinute() async {
        #expect(await load(Host.address(Array(repeating: nil, count: 12) + [200])) != nil)
        #expect(clock.waits.count == 12 && clock.waits.max() == .seconds(60))
    }

    @Test func oneTheHostHasntGotIsLeftAloneForAWhile() async {
        let url = Host.address(404, 200), other = Host.address(404)
        #expect(await load(url, else: other) == nil)
        #expect(await load(url, else: other) == nil)
        #expect(Host.asked(url) == 1 && Host.asked(other) == 1 && clock.waits.isEmpty, "not again each time its card shows")
        clock.pass(minutes: 11)
        #expect(await load(url, else: other) != nil, "a new upload's, made since")
    }

    @Test func onlyTheOneThatFailedIsAskedForAgain() async {
        let url = Host.address(404), other = Host.address(nil, 200)
        #expect(await load(url, else: other) != nil)
        #expect(Host.asked(url) == 1 && Host.asked(other) == 2)
    }

    @Test func whatIsntAPictureIsGivenUpOn() async {
        let page = Host.address(-200), elsewhere = Host.address(200, on: "example.com")
        #expect(await load(page) == nil && Host.asked(page) == 1)
        #expect(await load(elsewhere) == nil && Host.asked(elsewhere) == 0)
        #expect(clock.waits.isEmpty)
    }

    /// Every card that ever scrolled by would otherwise go on asking.
    @Test func aCardThatLeavesTheScreenStopsAsking() async throws {
        let look = try #require(NSAppearance(named: .darkAqua))
        let ink = CardInk(appearance: look, scale: 1), paint = GridPaint(appearance: look, scale: 1), drawings = CardDrawings()
        let pictures = GridPictures(cached: { _, _ in nil }, load: { [store, clock] in await loadPicture($0, fallback: $1, pixels: $2, from: store, pause: { try await clock.wait($0) }) },
                                    prefetch: { _, _ in })
        for clears in [true, false] {
            let url = Host.address(nil), face = Host.address(nil, on: "yt3.ggpht.com")
            var cell: GridCell? = GridCell(pictures: pictures)
            cell?.show(GridCard(video: FeedVideo(id: FeedVideo.sample(1).id, title: "One", channelID: "", channelTitle: "", duration: nil, timestamp: nil, thumbnailURL: url),
                                words: CardWords(title: "One", channel: "Channel", avatar: true), avatar: face),
                       shape: GridShape(cardWidth: 320), ink: ink, paint: paint, drawings: drawings)
            await until({ Host.asked(url) > 3 && Host.asked(face) > 3 })
            if clears { cell?.clear() } else { cell = nil }
            try await Task.sleep(for: .milliseconds(20))
            let asked = (Host.asked(url), Host.asked(face))
            try await Task.sleep(for: .milliseconds(60))
            #expect((Host.asked(url), Host.asked(face)) == asked, "\(clears ? "cleared" : "let go")")
        }
    }
}
