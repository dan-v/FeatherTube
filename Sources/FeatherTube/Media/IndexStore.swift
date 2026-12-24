import Foundation
import TubeCore

/// Parsed indexes by the file they belong to (`MediaAddress.file`), which outlives the address it was read from: a video resolved
/// again needs no second read. Warmed by hover pre-resolution so a click needs no network before the player item exists.
@MainActor final class IndexStore {
    /// The app's. What was read for one video serves its preview, its start and its next quality.
    static let shared = IndexStore()

    /// Reads the index at the front of the file at this address, by the deadline.
    typealias Read = @Sendable (_ url: URL, _ deadline: Date, _ duration: Double?, _ log: IndexReadLog) async throws -> FragmentIndex
    private let read: Read
    /// How long a read under way is worth joining, and how long one may take at all.
    private let joinable: TimeInterval, limit: TimeInterval
    /// Enough for the 32 cached videos (`StreamCache`), three files each, bounded independently of media length.
    private let capacity: Int

    init(joinable: TimeInterval = IndexedMedia.startLimit, limit: TimeInterval = IndexedMedia.readLimit, capacity: Int = 96, read: @escaping Read = {
        try await MediaIndexLoader.load([$0] + [MediaAddress.alternate($0)].compactMap { $0 }, deadline: $1, duration: $2, log: $3)
    }) {
        self.joinable = joinable; self.limit = limit; self.capacity = capacity; self.read = read
    }

    private var indexes: [String: (index: FragmentIndex, saved: Date, log: IndexReadLog)] = [:]
    /// One fetch per file: a click joins the warm-up's request instead of repeating it.
    @MainActor private final class Load {
        let id = UUID(), began = Date(), log = IndexReadLog()
        var task: Task<Void, Never>?
        var waiters: [UUID: (continuation: CheckedContinuation<FragmentIndex, Error>, limit: Task<Void, Never>)] = [:]
        func deliver(_ result: Result<FragmentIndex, Error>) {
            let pending = waiters; waiters.removeAll()
            for waiter in pending.values { waiter.limit.cancel(); waiter.continuation.resume(with: result) }
        }
    }
    private var loading: [String: Load] = [:]

    func cached(_ url: URL) -> FragmentIndex? {
        guard let entry = indexes[MediaAddress.file(url)], Date().timeIntervalSince(entry.saved) < 3600 else { return nil }
        return entry.index
    }
    func isReading(_ url: URL) -> Bool { loading[MediaAddress.file(url)] != nil }
    var reading: Int { loading.count }
    /// What reading this file's index took, or is taking.
    func log(_ url: URL) -> IndexReadLog? { loading[MediaAddress.file(url)]?.log ?? indexes[MediaAddress.file(url)]?.log }

    /// Everything read and being read goes: the session changed.
    func clear() {
        let pending = loading; loading.removeAll(); indexes.removeAll()
        for entry in pending.values { entry.task?.cancel(); entry.deliver(.failure(CancellationError())) }
    }

    /// `patience`: how long to wait for it. The read goes on after that, for whoever asks next.
    func index(for url: URL, within patience: TimeInterval = IndexedMedia.startLimit, duration: Double? = nil) async throws -> FragmentIndex {
        try Task.checkCancellation()
        if let cached = cached(url) { return cached }
        let file = MediaAddress.file(url), waiter = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                load(file, at: url, duration: duration).waiters[waiter] = (continuation, Task {
                    do { try await Task.sleep(for: .seconds(patience)) } catch { return }
                    leave(file, waiter, URLError(.timedOut))
                })
            }
        } onCancel: {
            Task { @MainActor in leave(file, waiter, CancellationError()) }
        }
    }

    /// For a rung that would be lost to the whole video if its one chance went to a moment without a connection: asked for again while
    /// that's what fails, until `patience` is up. A refusal is final.
    func persistentIndex(for url: URL, within patience: TimeInterval, duration: Double? = nil) async throws -> FragmentIndex {
        let deadline = Date().addingTimeInterval(patience)
        while true {
            do { return try await index(for: url, within: deadline.timeIntervalSinceNow, duration: duration) }
            catch where FailureMessage.isConnectionFailure(error) && deadline.timeIntervalSinceNow > 0.5 { try await Task.sleep(for: .seconds(0.5)) }
        }
    }

    /// The read under way for this file, or a new one. One that has gone `joinable` without an answer isn't worth joining: a new one
    /// starts beside it, for the same waiters, and whichever comes in first serves them.
    private func load(_ file: String, at url: URL, duration: Double?) -> Load {
        let old = loading[file]
        if let old, Date().timeIntervalSince(old.began) < joinable { return old }
        let entry = Load(), id = entry.id, log = entry.log
        if let old { entry.waiters = old.waiters; old.waiters.removeAll() }
        loading[file] = entry
        entry.task = Task { [read, limit] in
            let result: Result<FragmentIndex, Error>
            do { result = .success(try await read(url, Date().addingTimeInterval(limit), duration, log)) } catch { result = .failure(error) }
            // Cancelled, it's nobody's any more: another read answered first, or the store was cleared.
            if !Task.isCancelled { finished(file, id, result, log) }
        }
        return entry
    }

    private func finished(_ file: String, _ id: UUID, _ result: Result<FragmentIndex, Error>, _ log: IndexReadLog) {
        var read = false
        if case .success(let index) = result {
            if indexes.count >= capacity, let oldest = indexes.min(by: { $0.value.saved < $1.value.saved })?.key { indexes[oldest] = nil }
            indexes[file] = (index, Date(), log)
            read = true
        }
        guard let entry = loading[file], read || entry.id == id else { return }   // a newer read may still answer
        if entry.id != id { entry.task?.cancel() }
        loading[file] = nil
        entry.deliver(result)
    }

    /// The read goes on with nobody waiting: a slow start clicked again finds it further along, or done.
    private func leave(_ file: String, _ waiter: UUID, _ error: Error) {
        guard let left = loading[file]?.waiters.removeValue(forKey: waiter) else { return }
        left.limit.cancel()
        left.continuation.resume(throwing: error)
    }
}
