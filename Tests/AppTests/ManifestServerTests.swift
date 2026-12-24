import AVFoundation
import Darwin
import MediaFixtures
import Testing
@testable import TestSupport
@testable import FeatherTube

/// The playlists the player reads from this Mac, asked for over a bare socket.
@Suite struct ManifestServerTests {
    /// One connection, closed with its last use.
    final class Connection {
        private let socket: Int32
        init(to url: URL) throws {
            socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            var timeout = timeval(tv_sec: 5, tv_usec: 0), one: Int32 = 1
            setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
            setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(try #require(url.port)).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard connected == 0 else { throw Refused() }   // deinit closes it
        }
        deinit { close(socket) }
        func send(_ text: String) {
            var bytes = Data(text.utf8)
            while !bytes.isEmpty {
                let count = bytes.withUnsafeBytes { Darwin.send(socket, $0.baseAddress, $0.count, 0) }
                guard count > 0 else { return }   // answered and closed before all of it was sent
                bytes = bytes.dropFirst(count)
            }
        }
        /// Everything until the server closes.
        func response() -> String {
            var response = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = recv(socket, &buffer, buffer.count, 0), count > 0 { response.append(contentsOf: buffer.prefix(count)) }
            return String(decoding: response, as: UTF8.self)
        }
    }

    func answer(_ url: URL, _ request: String...) throws -> String {
        let connection = try Connection(to: url)
        for (number, part) in request.enumerated() {
            if number > 0 { usleep(10_000) }   // a packet of its own
            connection.send(part)
        }
        return connection.response()
    }
    func get(_ url: URL) throws -> String { try answer(url, "GET \(url.path) HTTP/1.1\r\n\r\n") }

    @Test func playlistsAreServedOnThisMacOnly() throws {
        let served = try ManifestServer.serve(["master.m3u8": Data("master-test".utf8), "audio.m3u8": Data("audio-test".utf8), "video-7.m3u8": Data("a rung".utf8)])
        let url = served.url, folder = url.deletingLastPathComponent()
        #expect(url.host == "127.0.0.1" && url.scheme == "http")
        let split = try answer(url, "GET \(url.path) HTTP/1.1\r\nHost: local", "host\r\n\r\n")
        #expect(split.hasPrefix("HTTP/1.1 200 OK\r\n") && split.hasSuffix("\r\n\r\nmaster-test"), "headers in two packets")
        #expect(split.contains("Content-Length: 11\r\n") && split.contains("Cache-Control: no-store\r\n"))
        let head = try answer(url, "HEAD \(url.path) HTTP/1.1\r\nHost: localhost\r\n\r\n")
        #expect(head.contains("Content-Length: 11\r\n") && head.hasSuffix("\r\n\r\n"))
        let audio = folder.appending(path: "audio.m3u8")
        #expect(try answer(audio, "GET \(audio.path) HTTP/1.0\r\n\r\n").hasSuffix("audio-test"))
        #expect(try get(folder.appending(path: "video-7.m3u8")).hasSuffix("a rung"))
        #expect(try get(folder.appending(path: "video-8.m3u8")).hasPrefix("HTTP/1.1 404"))
    }

    @Test func anythingElseIsRefused() throws {
        let served = try ManifestServer.serve(["master.m3u8": Data("master-test".utf8)]), url = served.url
        let stranger = try answer(url, "GET /\(UUID())/master.m3u8 HTTP/1.1\r\n\r\n")
        #expect(stranger.hasPrefix("HTTP/1.1 404 Not Found\r\n") && !stranger.contains("master-test"))
        #expect(try answer(url, "POST \(url.path) HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 405 Method Not Allowed\r\n"))
        #expect(try answer(url, "GET \(url.path) HTTP/1.1 extra\r\n\r\n").hasPrefix("HTTP/1.1 400 Bad Request\r\n"))
        #expect(try answer(url, "GET \(url.path) HTTP/1.1\r\nX-Large: " + String(repeating: "x", count: 16_384) + "\r\n\r\n")
            .hasPrefix("HTTP/1.1 431 Request Header Fields Too Large\r\n"))
    }

    @Test func aBigPlaylistArrivesWhole() throws {
        let served = try ManifestServer.serve(["master.m3u8": Data(repeating: 0x7E, count: 3_000_000)])
        #expect(try get(served.url).count { $0 == "~" } == 3_000_000)
    }

    /// A playlist still being read, and connections not yet asking, hold no other playlist back.
    @Test func aSlowPlaylistHoldsNoOtherBack() async throws {
        let held = AsyncStream<Void>.makeStream()
        let served = try ManifestServer.serve(["master.m3u8": Data("master-test".utf8)], lazy: [
            "video-1.m3u8": { @Sendable in for await _ in held.stream { break }; return Data("late".utf8) },
            "video-2.m3u8": { @Sendable in Data("rung".utf8) }, "video-3.m3u8": { @Sendable in nil }])
        let url = served.url, folder = url.deletingLastPathComponent()
        let waiting = try (0..<2).map { _ in try Connection(to: url) }, idle = try (0..<8).map { _ in try Connection(to: url) }
        for one in waiting { one.send("GET \(folder.appending(path: "video-1.m3u8").path) HTTP/1.1\r\n\r\n") }
        try await Task.sleep(for: .milliseconds(20))
        #expect(try get(url).hasSuffix("master-test"))
        #expect(try get(folder.appending(path: "video-2.m3u8")).hasSuffix("rung"))
        #expect(try get(folder.appending(path: "video-3.m3u8")).hasPrefix("HTTP/1.1 403"), "one that couldn't be read is refused, not missing")
        held.continuation.finish()
        #expect(waiting.allSatisfy { $0.response().hasSuffix("late") }, "and it's answered once it's read, to everyone who asked")
        withExtendedLifetime(idle) {}
    }

    /// One port for the app's life: letting go of an item takes its playlists away and leaves the others'.
    @Test func itemsShareOneServerAndLeaveIt() throws {
        let stays = try ManifestServer.serve(["master.m3u8": Data("stays".utf8)])
        var goes: ManifestServer.Served? = try ManifestServer.serve(["master.m3u8": Data("goes".utf8)])
        let left = try #require(goes?.url)
        #expect(left.port == stays.url.port)
        #expect(try get(left).hasSuffix("goes"))
        goes = nil
        #expect(try get(left).hasPrefix("HTTP/1.1 404"))
        #expect(try get(stays.url).hasSuffix("stays"))
    }

    /// A 403 from here says a size couldn't be read, as with no connection. One from where the media is says YouTube refused it.
    @MainActor @Test func onlyWhatOthersRefuseIsAmongAnItemsErrors() async throws {
        let elsewhere = DistantServer()
        elsewhere.set { $0.refusing = true }
        for (size, isOurs) in [("video.m3u8", true), (elsewhere.url("video.m3u8").absoluteString, false)] {
            let master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=100000,CODECS=\"avc1.64001f\",RESOLUTION=320x180\n\(size)\n"
            let served = try ManifestServer.serve(["master.m3u8": Data(master.utf8)], lazy: ["video.m3u8": { @Sendable in nil }])
            let item = AVPlayerItem(url: served.url), player = AVPlayer(playerItem: item)
            await until({ item.status == .failed }, "it has nothing to play")
            #expect(await item.errorLog?.events.contains { $0.errorStatusCode == -12660 } == true, "a 403, whoever says it")
            #expect(await item.recentErrors.isEmpty == isOurs)
            player.replaceCurrentItem(with: nil)
        }
    }
}
