import Foundation
import TubeCore

/// YouTube's web API, asked as the signed-in account: the only place that sends a request for it and the only one that tries again.
/// It serves one session. An answer that comes after that has gone is thrown away, as a cancellation (`PremiumSession.check`).
@MainActor
final class YouTubeClient {
    private let transport: any Transport
    private var context: AccountContext?
    private var readingContext: (fingerprint: String, demand: RequestDemand, task: Task<AccountContext, Error>)?

    init(transport: any Transport) { self.transport = transport }

    /// The session is over: stops what's out.
    func close() { transport.cancel() }

    /// Who asks, and what's done when YouTube refuses.
    enum Purpose {
        /// The account, or nobody when signed out. Tried once more with a fresh context.
        case read
        /// The account only. A helper run comes before the second try, since it keeps the cookies YouTube has changed; a read that
        /// fails falls back to one anyway (`Resolver.direct`).
        case change
        /// Nobody, signed in or not: the answer describes the video rather than the viewer.
        case anonymous
    }

    /// One request's answer. Up to megabytes of JSON, so it's decoded and read off the main actor.
    func ask<Value: Sendable>(_ path: String, _ payload: [String: Any], as purpose: Purpose = .read,
                              read: @escaping @Sendable ([String: Any]) throws -> Value) async throws -> Value {
        let epoch = PremiumSession.generation
        // An answer to nobody always says it's logged out.
        let signedIn = purpose != .anonymous && PremiumSession.read() != nil
        let answer = try await data(path, payload, as: purpose)
        let value = try await Task.detached(priority: RequestDemand.lane == .background ? .utility : .userInitiated) { try read(Self.accepted(answer, signedIn: signedIn)) }.value
        try PremiumSession.check(epoch)
        return value
    }

    nonisolated private static func accepted(_ answer: Data, signedIn: Bool) throws -> [String: Any] {
        guard let result = try JSONSerialization.jsonObject(with: answer) as? [String: Any], result["error"] == nil else {
            throw AppFailure(message: "YouTube refused this request. Nothing here has changed.")
        }
        if signedIn, let responseContext = result["responseContext"] as? [String: Any],
           let web = responseContext["mainAppWebResponseContext"] as? [String: Any], web["loggedOut"] as? Bool == true {
            throw SessionRejected()
        }
        return result
    }

    /// The answer as it came, for a reader that decodes it itself.
    func data(_ path: String, _ payload: [String: Any], as purpose: Purpose = .read) async throws -> Data {
        let epoch = PremiumSession.generation
        if purpose != .anonymous, let jar = PremiumSession.read() { return try await signedData(path, payload, jar, purpose, epoch, again: false) }
        guard purpose != .change else { throw PremiumSession.missing }
        FeedDiagnostics.record("net.public." + path)
        let data = try await transport.data(for: try PublicChannel.request(path, payload))
        try PremiumSession.check(epoch)
        return data
    }

    private func signedData(_ path: String, _ payload: [String: Any], _ jar: Data, _ purpose: Purpose, _ epoch: UUID, again: Bool) async throws -> Data {
        guard let cookies = SessionCookies(jar) else { throw SessionRejected(certain: false) }
        let context = try await context(for: cookies, epoch, fresh: again)
        var request = try URLRequest.youTube(path, payload, context: context.body, key: context.key)
        cookies.sign(&request, clientVersion: context.clientVersion, user: context.user)
        if let brand = context.brand { request.setValue(brand, forHTTPHeaderField: "X-Goog-PageId") }
        do {
            FeedDiagnostics.record("net.account." + path)
            let data = try await transport.data(for: request)
            try PremiumSession.check(epoch)
            return data
        } catch {
            try PremiumSession.check(epoch)
            try Task.checkCancellation()
            // A stale context must not outlive a rejection. A lost connection says nothing about it, nor does "slow down", and dropping
            // it would cost the home page again on the way back.
            guard let refusal = error as? HTTPFailure, !RequestPacer.isThrottle(status: refusal.status) else { throw error }
            self.context = nil
            AccountContext.forget()
            guard !again, [401, 403].contains(refusal.status) else { throw refusal }
            if purpose == .change { try await Resolver().refreshCredentials() }
            try PremiumSession.check(epoch)
            guard let jar = PremiumSession.read() else { throw refusal }
            return try await signedData(path, payload, jar, purpose, epoch, again: true)
        }
    }

    // MARK: The account's context

    private func context(for cookies: SessionCookies, _ epoch: UUID, fresh: Bool) async throws -> AccountContext {
        let fingerprint = cookies.fingerprint
        if let context, context.isCurrent(for: fingerprint) { return context }
        if !fresh, let saved = AccountContext.saved(for: fingerprint) {
            context = saved
            return saved
        }
        let found: AccountContext
        do { found = try await readContext(cookies, fingerprint) } catch {
            // A session that goes stops its requests: not a failure of this one.
            try PremiumSession.check(epoch)
            try Task.checkCancellation()
            throw error
        }
        try Task.checkCancellation()
        try PremiumSession.check(epoch)
        context = found
        found.save()
        return found
    }

    /// Requests that start together (a feed and the channel list, on connecting) share one read of the home page, and it outlives
    /// a page you leave because the next one needs it too.
    private func readContext(_ cookies: SessionCookies, _ fingerprint: String) async throws -> AccountContext {
        if let readingContext, readingContext.fingerprint == fingerprint {
            // A quiet refresh may have asked for it, and still be waiting its turn.
            if RequestDemand.lane == .interactive { await RequestPacer.youTube.promote(readingContext.demand) }
            return try await readingContext.task.value
        }
        FeedDiagnostics.record("net.homepage")
        let request = Self.request(URL(string: "https://www.youtube.com/?hl=en")!, cookies: cookies.header), transport = transport
        let demand = RequestDemand(RequestDemand.lane)
        let task = Task {
            let page = try await RequestDemand.$current.withValue(demand) { try await transport.data(for: request) }
            // A megabyte of page: searched off the main actor.
            return try await Task.detached(priority: .userInitiated) { try AccountContext(homePage: page, fingerprint: fingerprint) }.value
        }
        readingContext = (fingerprint, demand, task)
        defer { if readingContext?.fingerprint == fingerprint { readingContext = nil } }
        return try await task.value
    }

    /// A plain GET with the session's cookies.
    private static func request(_ url: URL, cookies: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(cookies, forHTTPHeaderField: "Cookie")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: Outside the API's lists

    /// Whose cookies these are, saved or not: one read of YouTube's account menu, with them alone. Throws `SessionRejected` when
    /// they don't sign in.
    func identity(cookies jar: Data) async throws -> AccountIdentity {
        guard let cookies = SessionCookies(jar, orThirdParty: true) else { throw SessionRejected() }
        var request = try PublicChannel.request("account/account_menu")
        cookies.sign(&request, clientVersion: PublicChannel.clientVersion)
        FeedDiagnostics.record("net.account.account_menu")
        let answer = try await transport.data(for: request)
        let found = await Task.detached(priority: .userInitiated) {
            (try? JSONSerialization.jsonObject(with: answer) as? [String: Any]).flatMap(AccountIdentity.parse)
        }.value
        guard let found else { throw SessionRejected() }
        return found
    }

    /// One GET to an address YouTube gave for reporting a watch, as yt-dlp's `_mark_watched` sends it. What comes back doesn't matter.
    func report(_ url: URL) async {
        guard WatchTracking.permitted(url), let jar = PremiumSession.read() else { return }
        FeedDiagnostics.record("net.watch_ping")
        _ = try? await transport.data(for: Self.request(url, cookies: YouTubeCookie.parse(jar).header))
    }
}
