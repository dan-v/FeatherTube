import AppKit
import Observation
import Security
import Synchronization
import TubeCore

extension Notification.Name {
    /// Someone signed in or out: whatever was asked under the last session no longer counts (`PremiumSession.generation`).
    static let sessionChanged = Notification.Name("FeatherTube.sessionChanged")
    /// Something about the session needs the person: `message` in its user info, else that the updated session couldn't be saved.
    static let sessionAttention = Notification.Name("FeatherTube.sessionAttention")
}

/// Session material stays out of the library and bundle. A development build can keep it in a private file instead of the Keychain.
@MainActor @Observable
final class PremiumSession {
    private(set) var connected: Bool
    var error: String?
    private(set) var revision = 0
    /// Read from any thread: a request looks again as it's sent, and the main one can be busy.
    nonisolated static var generation: UUID { current.withLock { $0 } }
    private nonisolated static let current = Mutex(UUID())
    nonisolated static func check(_ expected: UUID) throws {
        guard expected == generation else { throw CancellationError() }
    }
    private static func invalidate() {
        current.withLock { $0 = UUID() }
        Resolver.invalidateSession()
        YouTubeAccount.invalidateSession()
        NotificationCenter.default.post(name: .sessionChanged, object: nil)
    }
    /// Everything remembered about the session goes through here, so a test's session leaves nothing in this Mac's preferences.
    static var preferences = UserDefaults.standard
    @ObservationIgnored private var attentionObserver: NSObjectProtocol?
    private static let service = "personal.FeatherTube.youtube-session", earlierService = EarlierName.bundleID + ".youtube-session"
    private static let account = "youtube-cookies"
    /// Any change (a save, a sign-out, a retry) drops what the last read found, so the next one asks again.
    private static var cachedCookies: Data? { didSet { lookedUp = false; unreadable = nil } }
    /// Asked, whatever the answer was: every check (a dozen around launch) went back to the Keychain, and one that asks the person
    /// put its question up again each time.
    private static var lookedUp = false
    static let localSessionURL = AppFolders.support.appendingPathComponent("Development/youtube-session.cookies.txt")
    /// A private development home always uses its own file: it must never read, replace or delete the real Keychain session.
    /// The app people have never does: its session is in the Keychain and nowhere else.
    static var usesLocalSession: Bool {
        #if DEBUG || DEV_HARNESS
        AppFolders.usesDevelopmentHome || FileManager.default.fileExists(atPath: localSessionURL.path)
        #else
        false
        #endif
    }
    /// A launch flag for measurements and checks, which the shipping app ignores without a development session.
    static func devFlag(_ name: String) -> Bool { CommandLine.arguments.contains(name) && usesLocalSession }

    /// The Keychain answered something other than the item or its absence (a prompt denied after a rebuild, a locked keychain):
    /// whether there's a session isn't known, which isn't the same as signed out. Tried again when the app comes back.
    static private(set) var unreadable: OSStatus?
    /// When that was.
    static var answered = ContinuousClock.now

    init() {
        for key in PreferenceKey.retired { Self.preferences.removeObject(forKey: key) }
        connected = Self.read() != nil
        if !connected, let status = Self.unreadable { error = Self.unreadableMessage(status) }
        attentionObserver = NotificationCenter.default.addObserver(forName: .sessionAttention, object: nil, queue: .main) { [weak self] note in
            let message = note.userInfo?["message"] as? String
            MainActor.assumeIsolated { self?.error = message ?? "Playback can continue, but the updated session could not be saved. Sign in again in Settings." }
        }
    }
    static func read() -> Data? {
        guard !Self.preferences.bool(forKey: PreferenceKey.sessionDisconnected) else { return nil }
        if cachedCookies != nil || lookedUp { return cachedCookies }
        let (status, found) = saved()
        cachedCookies = found
        lookedUp = true; answered = .now
        unreadable = status == errSecSuccess || status == errSecItemNotFound ? nil : status
        return cachedCookies
    }

    // MARK: The Keychain

    /// The session as it was saved, or why it can't be had. A test answers in the Keychain's place.
    static var saved: () -> (OSStatus, Data?) = {
        if usesLocalSession { return (errSecSuccess, try? Data(contentsOf: localSessionURL)) }
        let item = keychainItem(service)
        guard item.0 == errSecItemNotFound else { return item }
        // Saved under the app's earlier name: it moves, so signing out can't leave it behind.
        let earlier = keychainItem(earlierService)
        if let found = earlier.1, saveKeychainItem(found) == errSecSuccess { deleteKeychainItem(earlierService) }
        return earlier
    }

    private static func keychainQuery(_ service: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    }
    private static func keychainItem(_ service: String) -> (OSStatus, Data?) {
        var item: CFTypeRef?
        let query = keychainQuery(service).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, status == errSecSuccess ? item as? Data : nil)
    }
    private static func saveKeychainItem(_ data: Data) -> OSStatus {
        let query = keychainQuery(service)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status }
        return SecItemAdd(query.merging([kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
    @discardableResult private static func deleteKeychainItem(_ service: String) -> OSStatus { SecItemDelete(keychainQuery(service) as CFDictionary) }

    private static func unreadableMessage(_ status: OSStatus) -> String {
        let reason = SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error \(status)"
        return "Couldn’t read your YouTube sign-in from the Keychain (\(reason)). Your feeds are kept; it’s tried again when you come back to the app."
    }

    /// What's said when something needs the session and there's none to use.
    static var missing: AppFailure { AppFailure(message: unreadable.map(unreadableMessage) ?? "Sign in to YouTube first.") }

    /// After an unreadable Keychain: asked again (coming back to the app), and signed in as before if it answers now.
    func retryUnreadable() {
        guard !connected, Self.unreadable != nil, !Self.preferences.bool(forKey: PreferenceKey.sessionDisconnected) else { return }
        Self.cachedCookies = nil
        guard Self.read() != nil else { error = Self.unreadable.map(Self.unreadableMessage); return }
        // The session that was there all along: no reset (that would drop the feeds kept for it), only signed in again.
        error = nil
        connected = true
    }

    // MARK: Signing in

    /// The signed-in account's name, as YouTube showed it when signing in.
    var accountName: String? { connected ? Self.preferences.string(forKey: PreferenceKey.accountName) : nil }

    /// The steps of signing in, as the sheet shows them.
    @ObservationIgnored private(set) lazy var signIn = SignInFlow(
        identity: { try await YouTubeAccount.identity(cookies: $0) },
        save: { [weak self] in try self?.save($0, of: $1) })

    func openSignIn() { error = nil; signIn.beginAgain() }

    var connecting: Bool { signIn.isBusy }

    /// A session just signed in to. Whose it is goes in before the save announces the change, since what's kept per account is
    /// checked then (`YouTubeAccount.accountKey`), and the last account's comes back if the save fails.
    private func save(_ cookies: Data, of identity: AccountIdentity) throws {
        let name = Self.preferences.string(forKey: PreferenceKey.accountName), handle = Self.preferences.string(forKey: PreferenceKey.accountHandle)
        func remember(_ name: String?, _ handle: String?) {
            Self.preferences.set(name, forKey: PreferenceKey.accountName)
            Self.preferences.set(handle, forKey: PreferenceKey.accountHandle)
        }
        remember(identity.name, identity.handle)
        do { try save(cookies) } catch { remember(name, handle); throw error }
        Resolver.clearPlaybackCache()
    }

    func save(_ data: Data) throws {
        try Self.persist(data)
        Self.preferences.set(false, forKey: PreferenceKey.sessionDisconnected)
        Self.invalidate()
        connected = true; revision &+= 1
    }

    /// Saves a session where it's kept: YouTube's cookies alone (`CookieJar.session`), in the Keychain or the development file.
    private static func persist(_ jar: Data) throws {
        let session = try CookieJar.session(in: jar)
        if cachedCookies == session { return }
        if usesLocalSession {
            let folder = localSessionURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try AppFolders.writePrivate(session, to: localSessionURL)
        } else {
            let status = saveKeychainItem(session)
            guard status == errSecSuccess else { throw AppFailure(message: "Could not save the session to Keychain (\(status)).", causes: [.init(what: "Keychain, OSStatus", code: Int(status))]) }
        }
        cachedCookies = session
    }

    /// Keeps the saved session as YouTube has just changed it: the jar a helper run left.
    /// A jar without a session in it (caught mid-write, or emptied) changes nothing. One that can't be saved is told, since the old
    /// cookies stop working before long. False: it isn't saved.
    @discardableResult static func keep(renewed jar: Data) -> Bool {
        do { try persist(jar); return true }
        catch is CookieJar.NotASession { return false }
        catch {
            FailureLog.note("Saving the renewed session", error)
            NotificationCenter.default.post(name: .sessionAttention, object: nil)
            return false
        }
    }

    func disconnect() {
        // Signed out first, so nothing reacting to the invalidation can still read the session.
        Self.cachedCookies = nil
        Self.preferences.set(true, forKey: PreferenceKey.sessionDisconnected)
        Self.invalidate()
        Self.preferences.removeObject(forKey: PreferenceKey.accountName)
        Self.preferences.removeObject(forKey: PreferenceKey.accountHandle)
        if FileManager.default.fileExists(atPath: Self.localSessionURL.path) {
            do { try FileManager.default.removeItem(at: Self.localSessionURL) }
            catch { self.error = "Could not remove the development session: \(error.localizedDescription)" }
        }
        var status = errSecItemNotFound
        if !AppFolders.usesDevelopmentHome {
            status = Self.deleteKeychainItem(Self.service)
            Self.deleteKeychainItem(Self.earlierService)
        }
        connected = false; revision &+= 1
        if status != errSecSuccess && status != errSecItemNotFound { error = "Could not remove the session from Keychain (\(status))." }
    }
}
