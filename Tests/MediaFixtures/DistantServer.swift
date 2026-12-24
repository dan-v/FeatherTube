import Foundation

/// A media host on this Mac, with the distance and the bandwidth of a real one, that misbehaves when asked to.
/// Each connection has a thread of its own: this is for tests and benchmarks.
public final class DistantServer: @unchecked Sendable {
    /// What a file's requests meet before they're answered.
    public enum Trouble: Sendable {
        case silence, delay(Double), status(Int), reset
        /// The whole file, whatever was asked for; everything from where the range starts; a range that isn't the one it says.
        case noRange, tooMuch, wrongRange
        /// The right range by its headers, and then a body that doesn't stop, or that does halfway.
        case endless, half
    }
    /// How the connection is, for every file on it, until it's changed.
    public struct Conditions: Sendable {
        public var bytesPerSecond: Double
        /// Resets every connection; says nothing more, for now; answers 403 (to every address without `allowed` in it).
        public var gone = false, hanging = false, refusing = false, allowed: String?
    }
    public struct Request: Sendable { public let name: String, first: Int, at: Date }

    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var pages: [String: @Sendable () -> Data?] = [:]
    private var troubles: [String: [Trouble]] = [:]
    private var always: [String: Trouble] = [:]
    private var log: [Request] = []
    private var freeAt = 0.0
    private var closed = false
    private let socket: Int32
    private let port: UInt16
    /// Seconds before an answer begins; a new connection waits two more of them, for its handshakes.
    private let roundTrip: Double
    private var conditions: Conditions

    public init(_ files: [String: Data] = [:], roundTrip: Double = 0, bitsPerSecond: Double = .infinity) {
        self.files = files; self.roundTrip = roundTrip; conditions = Conditions(bytesPerSecond: bitsPerSecond / 8)
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) == 0 && listen(socket, 64) == 0 && getsockname(socket, $0, &length) == 0 }
        }
        precondition(listening, "No local port")
        self.socket = socket; port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [weak self] in
            while case let connection = Darwin.accept(socket, nil, nil), connection >= 0 {
                var one: Int32 = 1
                setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(connection, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { [weak self] in self?.serve(connection); Darwin.close(connection) }
            }
        }
    }

    deinit { stop() }
    public func stop() {
        guard !lock.withLock({ let was = closed; closed = true; return was }) else { return }
        shutdown(socket, SHUT_RDWR); Darwin.close(socket)
    }

    public func url(_ name: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(name)")! }
    public func add(_ name: String, _ data: Data) { lock.withLock { files[name] = data } }
    /// A page answered at once, as the app's own server answers a playlist.
    public func page(_ name: String, _ make: @escaping @Sendable () -> Data?) { lock.withLock { pages[name] = make } }
    /// The next requests for this file meet these, one each; what comes after them is served.
    public func next(_ name: String, _ meets: Trouble...) { lock.withLock { troubles[name, default: []] += meets } }
    /// Every request for this file meets this. Nil ends it.
    public func every(_ name: String, _ meets: Trouble?) { lock.withLock { always[name] = meets } }
    public func set(_ change: (inout Conditions) -> Void) { lock.withLock { change(&conditions); freeAt = 0 } }
    public func has(_ name: String) -> Bool { lock.withLock { files[name] != nil } }
    public var requests: [Request] { lock.withLock { log } }
    public func count(_ name: String) -> Int { requests.count { $0.name == name } }
    public func forget() { lock.withLock { log.removeAll(); freeAt = 0 } }

    private func serve(_ connection: Int32) {
        var pending = Data(), fresh = true
        while let head = readHead(connection, &pending) {
            let lines = head.components(separatedBy: "\r\n"), words = lines[0].split(separator: " ")
            guard words.count == 3 else { return }
            let name = String(words[1].dropFirst().prefix { $0 != "?" })
            if let page = lock.withLock({ pages[name] }) {
                let body = page()
                guard send(connection, "HTTP/1.1 \(body == nil ? 404 : 200) -\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body?.count ?? 0)\r\n\r\n"),
                      body.map({ write(connection, $0) }) ?? true else { return }
                continue
            }
            let range = lines.first { $0.lowercased().hasPrefix("range: bytes=") }.map { $0.dropFirst(13).split(separator: "-") }
            let first = range?.first.flatMap { Int($0) } ?? 0
            let trouble: Trouble? = lock.withLock {
                log.append(Request(name: name, first: first, at: Date()))
                if troubles[name]?.isEmpty == false { return troubles[name]!.removeFirst() }
                return always[name]
            }
            Thread.sleep(forTimeInterval: roundTrip * (fresh ? 3 : 1)); fresh = false
            let now = untilHeard()
            guard !now.gone else { reset(connection); return }
            var status = now.refusing && now.allowed.map({ !words[1].contains($0) }) ?? true ? 403 : nil
            var ranged = range != nil, whole = false, short = 0, stops = false
            switch trouble {
            case .silence: waitForClose(connection); return
            case .reset: reset(connection); return
            case .delay(let seconds): Thread.sleep(forTimeInterval: seconds)
            case .status(let code): status = code
            case .noRange: ranged = false
            case .tooMuch: whole = true
            case .wrongRange: short = 1
            case .half: stops = true
            case .endless:
                let asked = range.flatMap { $0.count > 1 ? Int($0[1]) : nil } ?? 0, piece = Data(count: 16_384)
                guard send(connection, "HTTP/1.1 206 -\r\nContent-Type: video/mp4\r\nTransfer-Encoding: chunked\r\nContent-Range: bytes \(first)-\(asked)/99999999\r\n\r\n") else { return }
                while send(connection, "4000\r\n"), write(connection, piece), send(connection, "\r\n") { Thread.sleep(forTimeInterval: 0.005) }
                return
            case nil: break
            }
            guard let file = lock.withLock({ files[name] }), first < file.count, status == nil else {
                guard send(connection, "HTTP/1.1 \(status ?? 404) -\r\nContent-Length: 0\r\n\r\n") else { return }
                continue
            }
            let from = ranged ? first : 0, asked = ranged && !whole ? range.flatMap { $0.count > 1 ? Int($0[1]) : nil } : nil
            let last = min(file.count - 1, asked ?? file.count - 1)
            let kind = name.hasSuffix("vtt") ? "text/vtt" : name.hasSuffix("m4a") ? "audio/mp4" : "video/mp4"
            guard send(connection, "HTTP/1.1 \(ranged ? 206 : 200) -\r\nContent-Type: \(kind)\r\nAccept-Ranges: bytes\r\nContent-Length: \(last - from + 1)\r\n"
                       + (ranged ? "Content-Range: bytes \(from)-\(last - short)/\(file.count)\r\n" : "") + "\r\n") else { return }
            if stops { if write(connection, file[from...(from + last) / 2]) { waitForClose(connection) }; return }
            for start in stride(from: from, through: last, by: 16_384) {
                let piece = file[start...min(last, start + 16_383)]
                pace(piece.count)
                guard !untilHeard().gone, write(connection, piece) else { return }
            }
        }
    }

    /// The conditions, once it isn't hanging.
    private func untilHeard() -> Conditions {
        while true {
            let now = lock.withLock { conditions }
            guard now.hanging, !lock.withLock({ closed }) else { return now }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
    /// Closed as a connection that has gone is, rather than answered.
    private func reset(_ connection: Int32) {
        var hard = linger(l_onoff: 1, l_linger: 0)
        setsockopt(connection, SOL_SOCKET, SO_LINGER, &hard, socklen_t(MemoryLayout<linger>.size))
    }

    /// One bandwidth for every connection, as on a real line.
    private func pace(_ bytes: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let until = lock.withLock { freeAt = max(now, freeAt) + Double(bytes) / conditions.bytesPerSecond; return freeAt }
        if until > now { Thread.sleep(forTimeInterval: until - now) }
    }

    private func readHead(_ connection: Int32, _ pending: inout Data) -> String? {
        let end = Data("\r\n\r\n".utf8)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            if let found = pending.range(of: end) {
                let head = String(decoding: pending[pending.startIndex..<found.lowerBound], as: UTF8.self)
                pending = Data(pending[found.upperBound...])
                return head
            }
            let count = recv(connection, &buffer, buffer.count, 0)
            guard count > 0, pending.count < 65_536 else { return nil }
            pending.append(contentsOf: buffer.prefix(count))
        }
    }
    private func waitForClose(_ connection: Int32) { var byte: UInt8 = 0; while recv(connection, &byte, 1, 0) > 0 {} }
    private func send(_ connection: Int32, _ text: String) -> Bool { write(connection, Data(text.utf8)) }
    private func write(_ connection: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.send(connection, bytes.baseAddress! + offset, bytes.count - offset, 0)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
    }
}
