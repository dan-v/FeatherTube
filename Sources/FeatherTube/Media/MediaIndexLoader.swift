import Foundation
import Synchronization
import TubeCore

/// Reads bounded initialization and index ranges.
enum MediaIndexLoader {
    /// A SIDX uses 12 bytes per segment. Long videos can exceed 8 KiB before the first media byte.
    /// Size the first request conservatively from the known duration, keeping extra speculative data bounded.
    static func initialPrefixBytes(duration: Double?) -> Int {
        guard let duration, duration.isFinite, duration > 0 else { return 8_192 }
        let estimate = min(65_536, 4_096 + duration * 12)
        return max(8_192, Int((estimate / 4_096).rounded(.up)) * 4_096)
    }

    /// Reads the index from whichever of these answers first: the same file at its own address, then at another server's.
    static func load(_ servers: [URL], deadline: Date, duration: Double? = nil, log: IndexReadLog = IndexReadLog()) async throws -> FragmentIndex {
        var servers = servers, length = initialPrefixBytes(duration: duration)
        while true {
            let (prefix, server) = try await fetchPrefix(servers, length: length, deadline: deadline, log: log)
            do { return try FragmentIndex.parse(prefix) }
            catch FragmentIndex.Failure.incomplete(let required) {
                guard required > prefix.count, required <= FragmentIndex.maximumPrefixBytes,
                      prefix.count == length else { throw FragmentIndex.Failure.unsupported }
                length = min(FragmentIndex.maximumPrefixBytes, max(required, length * 2))
                servers.swapAt(0, server)   // the one that answered is asked first for the rest
            }
        }
    }

    /// An index read takes about 0.1 s, and 0.3 s on a cold connection: one that hasn't answered by now is probably stalled.
    static let hedgeDelay: TimeInterval = 0.3

    private enum Attempt: Sendable { case read(Data, server: Int), failed(Error, first: Bool), hedge }

    /// One read, and a second, from another server where there is one, if the first fails on the network or hasn't answered by
    /// `hedgeDelay`. The first good answer wins and the other read is cancelled. A refusal from the file's own address is final: the
    /// address has run out, or was signed for another network, and that's so on every server.
    private static func fetchPrefix(_ servers: [URL], length: Int, deadline: Date, log: IndexReadLog) async throws -> (Data, server: Int) {
        try Task.checkCancellation()
        guard deadline > Date() else { throw URLError(.timedOut) }
        return try await withThrowingTaskGroup(of: Attempt.self) { group in
            func launch(first: Bool, after delay: TimeInterval = 0) {
                let server = first ? 0 : servers.count - 1
                var request = URLRequest(url: servers[server])
                request.timeoutInterval = max(0.001, deadline.timeIntervalSinceNow)
                request.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                group.addTask { [request] in
                    do {
                        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                        let read = log.asked(first: first, elsewhere: server > 0)
                        return .read(try await (first ? PrefixReader.shared : .second).read(request, limit: length, deadline: deadline, log: log, as: read), server: server)
                    } catch { return .failed(error, first: first) }
                }
            }
            launch(first: true)
            group.addTask {
                try? await Task.sleep(for: .seconds(hedgeDelay))
                return .hedge
            }
            var asked = 1, failures: [Error] = []
            func askAgain(after delay: TimeInterval = 0) {
                guard asked == 1, !Task.isCancelled, deadline.timeIntervalSinceNow > 0.05 else { return }
                asked += 1; launch(first: false, after: delay)
            }
            defer { group.cancelAll() }
            while let attempt = try await group.next() {
                switch attempt {
                case .read(let data, let server): return (data, server)
                case .failed(let error, let first):
                    if Task.isCancelled { throw CancellationError() }
                    if first, error is FragmentIndex.Failure { throw error }
                    if first { failures.insert(error, at: 0) } else { failures.append(error) }
                    // A server that says it's busy gets a moment before it's asked again; another one doesn't need it.
                    let busy = (error as? URLError)?.code == .badServerResponse
                    askAgain(after: busy && servers.count == 1 ? 0.3 : 0)
                    if failures.count == asked { throw failures[0] }
                case .hedge: askAgain()
                }
            }
            throw URLError(.timedOut)
        }
    }
}

/// What reading one index took on the network, for the start log: times in milliseconds from when the read began, and no addresses.
final class IndexReadLog: Sendable {
    private struct Asked: Sendable { var facts: [String: Int], kinds: [String: String] }
    private let began = Date()
    private let requests = Mutex<[Asked]>([])

    fileprivate func asked(first: Bool, elsewhere: Bool) -> Int {
        requests.withLock {
            $0.append(Asked(facts: ["asked": since(Date())], kinds: ["server": first ? "own" : elsewhere ? "other" : "own again"]))
            return $0.count - 1
        }
    }
    fileprivate func answered(_ request: Int) { requests.withLock { $0[request].facts["won"] = 1 } }
    fileprivate func measured(_ request: Int, _ metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        func took(_ from: Date?, _ to: Date?) -> Int? { from.flatMap { from in to.map { Int(($0.timeIntervalSince(from) * 1000).rounded()) } } }
        let facts = ["dns": took(last.domainLookupStartDate, last.domainLookupEndDate), "connect": took(last.connectStartDate, last.connectEndDate),
                     "first_byte": last.responseStartDate.map(since), "done": last.responseEndDate.map(since)].compactMapValues { $0 }
        requests.withLock {
            $0[request].facts.merge(facts) { _, new in new }
            $0[request].kinds["protocol"] = last.networkProtocolName
        }
    }
    private func since(_ date: Date) -> Int { Int((date.timeIntervalSince(began) * 1000).rounded()) }

    /// One entry a request. A request still out has no `first_byte`.
    var summary: [[String: any Sendable]] {
        requests.withLock { $0.map { asked in (asked.facts as [String: any Sendable]).merging(asked.kinds) { number, _ in number } } }
    }
}

/// Reads a bounded range in whole chunks. The response is validated before any body is accepted
/// and the transfer is cancelled the moment it would exceed the limit, so an ignored Range header
/// can never pull a multi-gigabyte body. (Byte-at-a-time AsyncBytes cost ~6.5 µs per byte.)
private final class PrefixReader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = PrefixReader()
    /// A second read's own session: on the shared one it could be multiplexed onto the connection that stalled the first.
    static let second = PrefixReader()
    /// Cancellation may arrive before the continuation is registered. Defer task cancellation until
    /// registration so its delegate completion cannot race past an as-yet absent transfer.
    private final class CancellableRead: @unchecked Sendable {
        private let lock = NSLock()
        private let task: URLSessionDataTask
        private var registered = false
        private var cancelled = false
        init(_ task: URLSessionDataTask) { self.task = task }
        func resume() {
            lock.lock(); defer { lock.unlock() }
            registered = true
            if cancelled { task.cancel() } else { task.resume() }
        }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if registered { task.cancel() }
        }
    }
    private struct Transfer {
        let limit: Int
        var data = Data()
        var failure: Error?
        let continuation: CheckedContinuation<Data, Error>
        var expectedBytes = 0
        let log: IndexReadLog, request: Int
    }
    private let lock = NSLock()
    // Keyed by task identity: identifiers repeat across sessions.
    private var transfers: [ObjectIdentifier: Transfer] = [:]
    // Created once, eagerly: concurrent video and audio reads must share one session.
    private var session: URLSession!

    private override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    func read(_ request: URLRequest, limit: Int, deadline: Date, log: IndexReadLog, as number: Int) async throws -> Data {
        let task = session.dataTask(with: request)
        let read = CancellableRead(task)
        // The reason first: the task will only say it was cancelled, which is never a reason to ask again.
        let timeout = DispatchWorkItem { self.fail(task, URLError(.timedOut)); read.cancel() }
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { transfers[ObjectIdentifier(task)] = Transfer(limit: limit, continuation: continuation, log: log, request: number) }
                read.resume()
                DispatchQueue.global().asyncAfter(deadline: .now() + max(0, deadline.timeIntervalSinceNow), execute: timeout)
            }
        } onCancel: { read.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        // Busy, not refused: asked once more. A 403 is the same for every request on this address.
        if let status = (response as? HTTPURLResponse)?.statusCode, status == 429 || status == 403 || (500..<600).contains(status) {
            fail(dataTask, status == 403 ? FragmentIndex.Failure.refused : URLError(.badServerResponse)); completionHandler(.cancel); return
        }
        guard let transfer = lock.withLock({ transfers[ObjectIdentifier(dataTask)] }),
              let http = response as? HTTPURLResponse, http.statusCode == 206,
              let range = http.value(forHTTPHeaderField: "Content-Range"), range.hasPrefix("bytes 0-"),
              let slash = range.firstIndex(of: "/"),
              let end = Int(range[range.index(range.startIndex, offsetBy: 8)..<slash]),
              end >= 0, end < transfer.limit,
              response.expectedContentLength == -1 || response.expectedContentLength == end + 1 else {
            fail(dataTask, FragmentIndex.Failure.unsupported); completionHandler(.cancel); return
        }
        lock.withLock {
            transfers[ObjectIdentifier(dataTask)]?.expectedBytes = end + 1
            transfers[ObjectIdentifier(dataTask)]?.data.reserveCapacity(end + 1)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let overflow: Bool = lock.withLock {
            let key = ObjectIdentifier(dataTask)
            guard let remaining = transfers[key].map({ $0.expectedBytes - $0.data.count }) else { return false }
            guard data.count <= remaining else { return true }
            transfers[key]?.data.append(data)
            return false
        }
        if overflow { fail(dataTask, FragmentIndex.Failure.malformed); dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transfer = lock.withLock({ transfers[ObjectIdentifier(task)] }) else { return }
        transfer.log.measured(transfer.request, metrics)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: ObjectIdentifier(task)) }) else { return }
        if let failure = transfer.failure ?? error { transfer.continuation.resume(throwing: failure) }
        else if transfer.data.count == transfer.expectedBytes { transfer.log.answered(transfer.request); transfer.continuation.resume(returning: transfer.data) }
        else { transfer.continuation.resume(throwing: FragmentIndex.Failure.malformed) }
    }

    private func fail(_ task: URLSessionTask, _ error: Error) {
        lock.withLock { if transfers[ObjectIdentifier(task)]?.failure == nil { transfers[ObjectIdentifier(task)]?.failure = error } }
    }
}
