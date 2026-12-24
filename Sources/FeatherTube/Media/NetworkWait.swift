import Foundation
import Network
import TubeCore

/// Listens for the network while something is failed or stalled for want of it. There's no timer in the listening:
/// the system pushes path changes, and letting go of this object cancels the monitor.
@MainActor final class NetworkWait {
    /// Calls back with the path, at once and on every change, until the returned closure is called.
    typealias PathSource = (@escaping @Sendable (NetworkPath) -> Void) -> @Sendable () -> Void
    static let system: PathSource = { report in
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { report(NetworkPath($0)) }
        monitor.start(queue: DispatchQueue(label: "FeatherTube.NetworkWait", qos: .utility))
        return { monitor.cancel() }
    }

    private final class Listening: @unchecked Sendable {
        private let stop: @Sendable () -> Void
        init(stop: @escaping @Sendable () -> Void) { self.stop = stop }
        deinit { stop() }
    }

    private var listening: Listening?
    private var changes: NetworkPathChanges
    private var pending: Task<Void, Never>?
    private let delay: () -> TimeInterval
    private let online: () -> Void, offline: () -> Void, returned: () -> Void

    /// `online` and `offline` say how things stand and when they change; `returned` comes `delay()` seconds after the connection is back, if it stays.
    /// `missed`: it had changed before this began (`NetworkPathChanges`).
    init(path: PathSource = NetworkWait.system, missed: Bool = false, delay: @escaping () -> TimeInterval, online: @escaping () -> Void = {}, offline: @escaping () -> Void = {}, returned: @escaping () -> Void) {
        changes = NetworkPathChanges(missed: missed)
        self.delay = delay; self.online = online; self.offline = offline; self.returned = returned
        listening = Listening(stop: path { [weak self] path in
            Task { @MainActor [weak self] in self?.report(path) }
        })
    }

    private func report(_ path: NetworkPath) {
        switch changes.report(path) {
        case .none: break
        case .online: online()
        case .offline: pending?.cancel(); pending = nil; offline()
        case .returned:
            pending?.cancel()
            let wait = delay()
            pending = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                if !Task.isCancelled { self?.returned() }
            }
        }
    }
}

extension NetworkPath {
    init(_ path: NWPath) { self.init(satisfied: path.status == .satisfied, interface: path.availableInterfaces.first?.name) }
}
