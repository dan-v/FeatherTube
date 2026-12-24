import Foundation

/// How the Mac is connected: whether there's a usable path, and over what (Wi-Fi, Ethernet, a VPN).
public struct NetworkPath: Equatable, Sendable {
    public let satisfied: Bool, interface: String?
    public init(satisfied: Bool, interface: String?) { self.satisfied = satisfied; self.interface = interface }
}

/// What each report of the network path means to something waiting on it. The first says how things stand. The connection is back
/// when it was gone, or goes another way: what was open over the old one is as dead, and addresses may be signed for it.
public struct NetworkPathChanges: Sendable {
    public enum Change: Equatable, Sendable { case none, online, offline, returned }
    private var last: NetworkPath?
    private let missed: Bool
    /// `missed`: it had changed already when this began, so the first path that works is the connection coming back.
    public init(missed: Bool = false) { self.missed = missed }

    public mutating func report(_ now: NetworkPath) -> Change {
        defer { last = now }
        guard now.satisfied else { return last?.satisfied == false ? .none : .offline }
        guard let last else { return missed ? .returned : .online }
        return last == now ? .none : .returned
    }

    /// How long after the connection returns to try: long enough to settle, and no sooner than the recovery limit allows.
    public static func retryDelay(sinceLastRecovery: TimeInterval?, window: TimeInterval, settle: TimeInterval) -> TimeInterval {
        max(settle, sinceLastRecovery.map { window - $0 } ?? 0)
    }
}

public extension FailureMessage {
    /// The connection failed, by the error or any it wraps, or by what the helper said. An answer from YouTube, however bad, is not this.
    static func isConnectionFailure(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let ns = current {
            if isUnreachable(domain: ns.domain, code: ns.code) { return true }
            current = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return isConnectionMessage(error.localizedDescription)
    }

    /// The network is gone, rather than slow: a path that timed out may well be the broken one.
    static func saysOffline(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }

    /// The helper reports failures as text. "YouTube didn’t answer" isn't here: it says nothing about the network.
    static func isConnectionMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return message == unreachable || ["not connected to the internet", "appears to be offline", "network connection was lost", "network is unreachable", "no route to host",
                                          "nodename nor servname", "name or service not known", "name resolution", "getaddrinfo failed", "could not resolve host",
                                          "connection refused", "connection reset", "connection timed out", "request timed out", "read timed out", "read operation timed out",
                                          "failed to establish a new connection", "transporterror"].contains { lower.contains($0) }
    }
}
