import Foundation
import Observation
import TubeCore

@MainActor
@Observable
final class ChannelLookup {
    var query = "" { didSet { if query != oldValue { cancel() } } }
    private(set) var finding = false
    private(set) var result: Channel?
    private(set) var error: String?
    @ObservationIgnored private let load: @MainActor (String) async throws -> Channel
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var requestID = UUID()

    init(load: @escaping @MainActor (String) async throws -> Channel = { try await PublicChannel.lookUp($0) }) {
        self.load = load
    }

    deinit { task?.cancel() }

    func cancel() {
        requestID = UUID()
        task?.cancel(); task = nil
        if finding { finding = false }
        if result != nil { result = nil }
        if error != nil { error = nil }
    }

    func find() {
        let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !finding else { return }
        cancel(); finding = true
        let id = requestID, load = load
        task = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let channel = try await load(input)
                guard !Task.isCancelled, let self, self.requestID == id else { return }
                self.result = channel
                self.finding = false; self.task = nil
            } catch {
                guard !Task.isCancelled, let self, self.requestID == id else { return }
                self.error = FailureMessage.pageSummary(error.localizedDescription)
                self.finding = false; self.task = nil
            }
        }
    }
}
