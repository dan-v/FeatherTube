import Foundation
import TubeCore

/// What a request for the account must say about it besides its cookies, as YouTube's home page gives it. Kept across launches,
/// or a launch's first request would download that page, a megabyte, just to read this. Holds no cookies.
struct AccountContext: @unchecked Sendable {   // JSON that never changes
    /// The body's `context`.
    let body: [String: Any]
    let clientVersion: String
    /// Which of the accounts signed in together.
    let user: String
    /// The brand account in use, if it's one.
    let brand: String?
    let key: String?
    /// The session it was read for (`SessionCookies.fingerprint`). Not all its cookies: the helper changes some at each run.
    private let fingerprint: String
    private let read: Date
    private let settings: [String: Any]

    private init(_ settings: [String: Any], fingerprint: String, read: Date) throws {
        if settings["LOGGED_IN"] as? Bool == false { throw SessionRejected() }
        guard var body = settings["INNERTUBE_CONTEXT"] as? [String: Any],
              let version = (body["client"] as? [String: Any])?["clientVersion"] as? String else {
            throw AppFailure(message: "YouTube didn’t recognise your sign-in. Sign in again.")
        }
        brand = settings["DELEGATED_SESSION_ID"] as? String
        if let brand {
            var user = body["user"] as? [String: Any] ?? [:]
            user["onBehalfOfUser"] = brand
            body["user"] = user
        }
        self.body = body
        clientVersion = version
        user = String(describing: settings["SESSION_INDEX"] ?? 0)
        key = settings["INNERTUBE_API_KEY"] as? String
        self.settings = settings; self.fingerprint = fingerprint; self.read = read
    }

    init(homePage: Data, fingerprint: String) throws {
        let kept = ["LOGGED_IN", "INNERTUBE_CONTEXT", "DELEGATED_SESSION_ID", "INNERTUBE_API_KEY", "SESSION_INDEX"]
        var settings: [String: Any] = [:]
        for object in PageJSON.objects(in: String(decoding: homePage, as: UTF8.self), after: "ytcfg.set(") {
            settings.merge(object.filter { kept.contains($0.key) }) { $1 }
        }
        try self.init(settings, fingerprint: fingerprint, read: Date())
    }

    /// A day at most; one YouTube refuses is read again at once.
    func isCurrent(for fingerprint: String) -> Bool { self.fingerprint == fingerprint && Date().timeIntervalSince(read) < 24 * 3600 }

    // MARK: Across launches

    private static var file: URL { AppFolders.caches.appendingPathComponent("account-config.json") }

    static func saved(for fingerprint: String) -> AccountContext? {
        guard let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let owner = object["fingerprint"] as? String, let saved = object["saved"] as? Double, let settings = object["config"] as? [String: Any],
              let context = try? AccountContext(settings, fingerprint: owner, read: Date(timeIntervalSince1970: saved)) else { return nil }
        return context.isCurrent(for: fingerprint) ? context : nil
    }

    func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: ["fingerprint": fingerprint, "saved": read.timeIntervalSince1970, "config": settings]) else { return }
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? AppFolders.writePrivate(data, to: Self.file)
    }

    static func forget() { try? FileManager.default.removeItem(at: file) }
}
