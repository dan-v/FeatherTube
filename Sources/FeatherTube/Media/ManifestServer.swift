import Foundation
import Synchronization

/// Serves HLS playlists on loopback; AVFoundation fetches the media itself from the CDN. There is one for the app's life. Each item's
/// playlists are put in it and taken out again (`Served`), without waiting: its port is known as soon as it exists, and everything
/// after that happens on its own queue.
final class ManifestServer: @unchecked Sendable {
    /// One item's playlists, answered for as long as this is kept.
    final class Served: Sendable {
        let url: URL
        private let server: ManifestServer, name: String
        fileprivate init(_ server: ManifestServer, _ name: String, master: String) {
            self.server = server; self.name = name
            url = URL(string: "http://127.0.0.1:\(server.port)/\(name)/\(master)")!
        }
        deinit { server.remove(name) }
    }

    /// Playlists read when the player first asks for them; nil answers 403 and the player stays off that rendition.
    typealias Lazy = @Sendable () async -> Data?

    private final class Item {
        var resources: [String: Data]
        let lazy: [String: Lazy]
        /// One load per playlist however many requests ask for it while it runs.
        var loads: [String: Task<Void, Never>] = [:]
        var waiting: [String: [Request]] = [:]
        init(resources: [String: Data], lazy: [String: Lazy]) { self.resources = resources; self.lazy = lazy }
    }
    private final class Request {
        let channel: DispatchIO
        var bytes = Data(), read = false, head = false
        var timeout: DispatchWorkItem?
        init(_ channel: DispatchIO) { self.channel = channel }
    }

    private static let running = Mutex<ManifestServer?>(nil)
    private let queue = DispatchQueue(label: "FeatherTube.manifests", qos: .userInitiated)
    private let port: UInt16
    private let arrivals: DispatchSourceRead
    // Accessed only on queue.
    private var items: [String: Item] = [:]
    private var requests: [ObjectIdentifier: Request] = [:]
    /// Connections at once, idle ones included: a refused connection is a playlist the player retries seconds later.
    /// Loopback only and behind unguessable names, so the bound is a safety limit, not a budget.
    private static let connectionLimit = 64
    /// Reading a request's headers is quick on loopback; answering one can wait on an index read from the CDN.
    private static let readTimeout: TimeInterval = 1.5, answerTimeout: TimeInterval = 20

    static func serve(_ resources: [String: Data], lazy: [String: Lazy] = [:], master: String = "master.m3u8") throws -> Served {
        let server = try running.withLock { running in
            if let running { return running }
            let started = try ManifestServer()
            running = started
            return started
        }
        let name = UUID().uuidString
        // Before any request for it: the player learns the address only after this.
        server.queue.async { server.items[name] = Item(resources: resources, lazy: lazy) }
        return Served(server, name, master: master)
    }

    /// Whether an address is one of its playlists, there still or not.
    static func serves(_ address: String?) -> Bool {
        guard let address, let port = running.withLock({ $0?.port }) else { return false }
        return address.hasPrefix("http://127.0.0.1:\(port)/")
    }

    private init() throws {
        func check(_ answer: Int32) throws { if answer < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) } }
        let listening = socket(AF_INET, SOCK_STREAM, 0)
        try check(listening)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
        do {
            try withUnsafeMutablePointer(to: &address) {
                try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    try check(bind(listening, $0, length))
                    try check(getsockname(listening, $0, &length))
                }
            }
            try check(fcntl(listening, F_SETFL, O_NONBLOCK))
            try check(fcntl(listening, F_SETFD, FD_CLOEXEC))   // not for the helpers the app starts
            try check(listen(listening, 64))
        } catch { close(listening); throw error }
        port = UInt16(bigEndian: address.sin_port)
        arrivals = DispatchSource.makeReadSource(fileDescriptor: listening, queue: queue)
        arrivals.setEventHandler { [unowned self] in accept(from: listening) }   // the app's, for its life
        arrivals.activate()
    }

    private func remove(_ name: String) {
        queue.async { [self] in
            guard let item = items.removeValue(forKey: name) else { return }
            item.loads.values.forEach { $0.cancel() }
            item.waiting.values.joined().forEach(finish)
        }
    }

    private func accept(from listening: Int32) {
        while case let connection = Darwin.accept(listening, nil, nil), connection >= 0 {
            guard requests.count < Self.connectionLimit else { close(connection); continue }
            var one: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            let channel = DispatchIO(type: .stream, fileDescriptor: connection, queue: queue) { _ in close(connection) }
            channel.setLimit(lowWater: 1)   // each piece as it comes
            let request = Request(channel)
            requests[ObjectIdentifier(request)] = request
            limit(request, to: Self.readTimeout) { $0.finish($1) }
            channel.read(offset: 0, length: 16_385, queue: queue) { [weak self, weak request] done, data, _ in
                guard let self, let request, !request.read else { return }
                if let data { request.bytes.append(contentsOf: data) }
                if request.bytes.range(of: Data("\r\n\r\n".utf8)) != nil { request.read = true; handle(request) }
                else if request.bytes.count > 16_384 { request.read = true; respond(request, status: "431 Request Header Fields Too Large") }
                else if done { finish(request) }
            }
        }
        // Out of files, say: the connection is still there to accept, and asking again at once would only spin.
        if errno != EWOULDBLOCK, errno != ECONNABORTED {
            arrivals.suspend()
            queue.asyncAfter(deadline: .now() + 0.1) { [self] in arrivals.resume() }
        }
    }

    private func limit(_ request: Request, to seconds: TimeInterval, then: @escaping (ManifestServer, Request) -> Void) {
        request.timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak request] in if let self, let request { then(self, request) } }
        request.timeout = timeout
        queue.asyncAfter(deadline: .now() + seconds, execute: timeout)
    }

    private func handle(_ request: Request) {
        let line = String(decoding: request.bytes.prefix { $0 != 0x0D }, as: UTF8.self)
        let fields = line.split(separator: " ")
        guard fields.count == 3, fields[2] == "HTTP/1.1" || fields[2] == "HTTP/1.0" else { respond(request, status: "400 Bad Request"); return }
        guard fields[0] == "GET" || fields[0] == "HEAD" else { respond(request, status: "405 Method Not Allowed"); return }
        request.head = fields[0] == "HEAD"
        let path = fields[1].split(separator: "/", omittingEmptySubsequences: false).map(String.init)   // "", the item's name, the playlist's
        guard path.count == 3, path[0].isEmpty, let item = items[path[1]] else { respond(request, status: "404 Not Found"); return }
        let name = path[2]
        if let body = item.resources[name] { respond(request, status: "200 OK", body: body); return }
        guard let load = item.lazy[name] else { respond(request, status: "404 Not Found"); return }
        // The headers are in; from here the clock is the answer's, which may wait on the network.
        limit(request, to: Self.answerTimeout) { [weak item] server, request in
            item?.waiting[name]?.removeAll { $0 === request }
            server.respond(request, status: "504 Gateway Timeout")
        }
        item.waiting[name, default: []].append(request)
        guard item.loads[name] == nil else { return }
        let owner = path[1]
        item.loads[name] = Task { [weak self] in
            let body = await load()
            self?.queue.async { [weak self] in self?.loaded(name, body, for: owner) }
        }
    }

    private func loaded(_ name: String, _ body: Data?, for owner: String) {
        guard let item = items[owner] else { return }
        item.loads[name] = nil
        if let body { item.resources[name] = body }
        for request in item.waiting.removeValue(forKey: name) ?? [] {
            // Not 404: AVPlayer asks for a missing playlist again for ever. Refused, it leaves the rung alone, and with nothing else to
            // play its item fails, which is what gets the stream resolved again.
            if let body { respond(request, status: "200 OK", body: body) } else { respond(request, status: "403 Forbidden") }
        }
    }

    private func respond(_ request: Request, status: String, body: Data = Data()) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
        if !request.head { response.append(body) }
        request.channel.write(offset: 0, data: response.withUnsafeBytes { DispatchData(bytes: $0) }, queue: queue) { [weak self, weak request] done, _, _ in
            if done, let request { self?.finish(request) }
        }
    }

    private func finish(_ request: Request) {
        request.timeout?.cancel(); request.timeout = nil
        requests.removeValue(forKey: ObjectIdentifier(request))
        request.channel.close(flags: .stop)
    }
}
