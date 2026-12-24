import Observation

/// Something that just happened, said over the picture for a while, six seconds unless told otherwise; the last one said is the one
/// that shows (`PlayerNotice`).
@MainActor @Observable final class BriefNotice<Value: Equatable> {
    private(set) var value: Value?
    @ObservationIgnored private let lasting: Duration
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(lasting: Duration = .seconds(6)) { self.lasting = lasting }

    /// Nil takes it down.
    func show(_ value: Value?) {
        expiry?.cancel()
        if self.value != value { self.value = value }
        guard value != nil else { return }
        expiry = Task { [weak self, lasting] in
            try? await Task.sleep(for: lasting)
            if !Task.isCancelled { self?.value = nil }
        }
    }
}
