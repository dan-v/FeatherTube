import AVFoundation
import Network
import TubeCore

/// What the network allows: whether it's metered (a hotspot) or in Low Data Mode, pushed by the system on path changes, how fast
/// media has been coming, and since when it's this network.
final class NetworkConditions: @unchecked Sendable {
    static let shared = NetworkConditions()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var expensive = false, constrained = false, weak = false
    private var changes = NetworkPathChanges(), began = Date()
    private var measured: Double?

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            lock.withLock {
                expensive = path.isExpensive
                constrained = path.isConstrained
                weak = path.linkQuality == .minimal
                if changes.report(NetworkPath(path)) == .returned { began = Date(); measured = nil }   // perhaps another: nothing is known of it
            }
        }
        monitor.start(queue: DispatchQueue(label: "FeatherTube.NetworkConditions", qos: .utility))
    }

    /// `slow`: a weak link, or media that lately came slower than a guess is worth.
    var current: (expensive: Bool, constrained: Bool, slow: Bool) {
        lock.withLock { (expensive, constrained, weak || measured.map { $0 < PrefetchPolicy.slowThroughput } ?? false) }
    }

    /// When the connection last came back or went another way; before that, when the app started. Addresses from earlier may be signed
    /// for another network, and what failed earlier says little about who was asked.
    var since: Date { lock.withLock { began } }

    /// Bits per second media came at lately, as AVPlayer observes it. Nil until something has played on this network.
    var throughput: Double? { lock.withLock { measured } }

    /// Small files measure low, since the waiting counts in: a better figure is taken at once, a worse one halfway.
    func note(throughput: Double) {
        guard throughput.isFinite, throughput > 0 else { return }
        lock.withLock { measured = max(throughput, measured.map { ($0 + throughput) / 2 } ?? 0) }
    }

    /// Forgets what was measured, for the tests.
    func forgetThroughput() { lock.withLock { measured = nil } }
}
