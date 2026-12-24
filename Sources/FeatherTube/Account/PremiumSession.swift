import AppKit
import Observation
import Security
import TubeCore

extension Notification.Name {
    /// Someone signed in or out: whatever was asked under the last session no longer counts (`PremiumSession.generation`).
    static let sessionChanged = Notification.Name("FeatherTube.sessionChanged")
    /// Something about the session needs the person: `message` in its user info, else that the updated session couldn't be saved.
    static let sessionAttention = Notification.Name("FeatherTube.sessionAttention")
}

/// Session material stays out of the library and bundle. An explicit private development export takes precedence over Keychain.
@MainActor @Observable
final class PremiumSession {
    private(set) var connected: Bool
    var error: String?
    private(set) var revision = 0
    static private(set) var generation = UUID()
    static func check(_ expected: UUID) throws {
        guard expected == generation else { throw CancellationError() }
    }
    private static func invalidate() {
        generation = UUID()
        Resolver.invalidateSession()
        YouTubeAccount.invalidateSession()
        NotificationCenter.default.post(name: .sessionChanged, object: nil)
    }
    /// Everything remembered about the session goes through here, so a test's session leaves nothing in this Mac's preferences.
    static var preferences = UserDefaults.standard
    @ObservationIgnored private var attentionObserver: NSObjectProtocol?
    private static let service = "personal.FeatherTube.youtube-session", earlierService = EarlierName.bundleID + ".youtube-session"
    private static let account = "youtube-cookies"
    /// Any change (a save, a sign-out, a retry) drops `lookedUp`, so the next read asks again.
    private static var cachedCookies: Data? { didSet { lookedUp = false } }
    /// The last read had an answer, "none" included: signed out, every check (a dozen around launch) went back to
    /// the Keychain. An unreadable Keychain isn't an answer.
    private static var lookedUp = false
    static let localSessionURL = AppFolders.support.appendingPathComponent("Development/youtube-session.cookies.txt")
    /// A private development home always uses its own file: it must never read, replace or delete the real Keychain session.
    static var usesLocalSession: Bool { AppFolders.usesDevelopmentHome || FileManager.default.fileExists(atPath: localSessionURL.path) }
    /// A launch flag for measurements and checks, which the shipping app ignores without a development session.
    static func devFlag(_ name: String) -> Bool { CommandLine.arguments.contains(name) && usesLocalSession }

    /// The Keychain answered something other than the item or its absence (a prompt denied after a rebuild, a locked keychain):
    /// whether there's a session isn't known, which isn't the same as signed out. Tried again when the app comes back.
    static private(set) var unreadable: OSStatus?

    init() {
        connected = Self.read() != nil
        if !connected, let status = Self.unreadable { error = Self.unreadableMessage(status) }
        attentionObserver = NotificationCenter.default.addObserver(forName: .sessionAttention, object: nil, queue: .main) { [weak self] note in
            let message = note.userInfo?["message"] as? String
            MainActor.assumeIsolated { self?.error = message ?? "Playback can continue, but the updated session could not be saved. Reconnect YouTube in Settings." }
        }
    }
    static func read() -> Data? {
        guard !Self.preferences.bool(forKey: PreferenceKey.sessionDisconnected) else { return nil }
        if let cachedCookies { return cachedCookies }
        if lookedUp { return nil }
        if usesLocalSession {
            cachedCookies = try? Data(contentsOf: localSessionURL)
            lookedUp = true
            return cachedCookies
        }
        var (status, found) = keychainItem(service)
        if status == errSecItemNotFound {
            // Saved under the app's earlier name: it moves, so signing out can't leave it behind.
            (status, found) = keychainItem(earlierService)
            if let found, saveKeychainItem(found) == errSecSuccess { deleteKeychainItem(earlierService) }
        }
        unreadable = status == errSecSuccess || status == errSecItemNotFound ? nil : status
        cachedCookies = found
        lookedUp = unreadable == nil
        return cachedCookies
    }

    // MARK: The Keychain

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

    func importSession() {
        let panel = NSOpenPanel()
        panel.message = "Choose a Netscape cookies.txt export for your YouTube account. The session is saved in the Keychain."
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let cookies: Data
        do { cookies = try Data(contentsOf: url) } catch { self.error = error.localizedDescription; return }
        // Whose session it is, as the browser sign-in asks before offering one: an expired export is said so rather than
        // shown as signed in with no name.
        Task { @MainActor in
            let identity: AccountIdentity
            do { identity = try await YouTubeAccount.identity(cookies: cookies) }
            catch { self.error = "YouTube didn’t accept this session file: \(error.localizedDescription)"; return }
            do {
                try save(cookies, of: identity)
                Self.preferences.removeObject(forKey: PreferenceKey.browserProfileBookmark)
                self.error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    // MARK: Signing in

    /// The remembered browser profile, from its bookmark and which browser it belongs to (Chrome before other browsers were read).
    var rememberedProfile: BrowserProfile? {
        guard let bookmark = Self.preferences.data(forKey: PreferenceKey.browserProfileBookmark) else { return nil }
        var stale = false
        guard let directory = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        let browser = Self.preferences.string(forKey: PreferenceKey.browserProfileKind).flatMap(BrowserKind.init(rawValue:)) ?? .chrome
        let name = BrowserProfiles.discover(browsers: [browser]).first { $0.directory.standardizedFileURL == directory.standardizedFileURL }?.name
        return BrowserProfile(browser: browser, name: name ?? directory.lastPathComponent, directory: directory)
    }

    /// What Settings says the session came from ("Chrome — Work"): worked out once per remembered profile, since it reads the
    /// browser's files (its Local State, the profile folder), not at each redraw.
    var rememberedProfileLabel: String? {
        let bookmark = Self.preferences.data(forKey: PreferenceKey.browserProfileBookmark)
        if let cached = profileLabelCache, cached.bookmark == bookmark { return cached.label }
        let label = rememberedProfile?.label
        profileLabelCache = (bookmark, label)
        return label
    }
    @ObservationIgnored private var profileLabelCache: (bookmark: Data?, label: String?)?

    /// The signed-in account's name, as YouTube showed it when signing in.
    var accountName: String? { connected ? Self.preferences.string(forKey: PreferenceKey.accountName) : nil }

    /// The steps of signing in, as the sheet shows them.
    @ObservationIgnored private(set) lazy var signIn = SignInFlow(.init(
        identity: { try await YouTubeAccount.identity(cookies: $0) },
        find: { first in await Task.detached(priority: .userInitiated) { SignInBrowsers.look(first: first) }.value },
        remembered: { [weak self] in self?.rememberedProfile?.directory },
        read: { try await SessionReading.current($0, $1) }, save: { [weak self] in try self?.finishSignIn($0, from: $1) },
        openYouTube: { SignInBrowsers.openYouTube(in: $0) },
        browserVersion: { SignInBrowsers.version($0) }))

    func beginSignIn(expired: Bool = false) { error = nil; signIn.begin(expired: expired) }

    /// A profile folder chosen by hand, for a browser installed or kept somewhere unusual. Nil when the panel was cancelled.
    func chooseProfileFolder() -> BrowserProfile? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Use Profile"
        panel.message = "Choose a browser profile folder signed in to YouTube. In Chrome, its Profile Path is shown in chrome://version."
        panel.directoryURL = rememberedProfile?.directory ?? BrowserProfiles.applicationSupport
        guard panel.runModal() == .OK, let folder = panel.url else { return nil }
        let browser = BrowserProfiles.browser(for: folder) ?? (FileManager.default.fileExists(atPath: folder.appendingPathComponent("cookies.sqlite").path) ? .firefox : .chrome)
        return BrowserProfile(browser: browser, name: folder.lastPathComponent, directory: folder)
    }

    /// The session goes to Keychain (or the development file), and the profile is remembered for refreshing it. One from Google's page
    /// is the app's own: no browser has it to refresh it from, or to change it behind the app's back.
    private func finishSignIn(_ session: SignInFlow.Session, from profile: BrowserProfile?) throws {
        try save(session.cookies, of: session.identity)
        guard let profile else {
            for key in [PreferenceKey.browserProfileBookmark, PreferenceKey.browserProfileKind, PreferenceKey.browserReadByApp] { Self.preferences.removeObject(forKey: key) }
            Self.preferences.set(Date(), forKey: PreferenceKey.browserSessionRefreshedAt)
            return
        }
        Self.preferences.set(Self.bookmark(profile), forKey: PreferenceKey.browserProfileBookmark)
        Self.preferences.set(profile.browser.rawValue, forKey: PreferenceKey.browserProfileKind)
        Self.preferences.set(session.reader == .app, forKey: PreferenceKey.browserReadByApp)
        Self.preferences.set(Date(), forKey: PreferenceKey.browserSessionRefreshedAt)
    }

    /// Without one the session works, but is never copied again from the browser as its cookies change.
    private static func bookmark(_ profile: BrowserProfile) -> Data? {
        do {
            return try profile.directory.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch { FailureLog.note("Remembering the browser profile", error); return nil }
    }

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

    /// Saves a session where it's kept: YouTube's cookies alone (`BrowserCookies.session`), in the Keychain or the development file.
    private static func persist(_ jar: Data) throws {
        let session = try BrowserCookies.session(in: jar)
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

    /// Keeps the saved session as YouTube has just changed it: the jar a helper run left, or the same account's from the browser.
    /// A jar without a session in it (caught mid-write, or emptied) changes nothing. One that can't be saved is told, since the old
    /// cookies stop working before long. False: it isn't saved.
    @discardableResult static func keep(renewed jar: Data) -> Bool {
        do { try persist(jar); return true }
        catch is BrowserCookies.NotASession { return false }
        catch {
            FailureLog.note("Saving the renewed session", error)
            NotificationCenter.default.post(name: .sessionAttention, object: nil)
            return false
        }
    }

    /// A user-selected read-only bookmark keeps the browser connection current as cookies rotate.
    /// Off the main actor: the copy runs SQLite and can wait a second on one of Chrome's commits.
    static func browserSnapshot() async throws -> BrowserCopy? {
        let epoch = generation
        guard let (snapshot, browser) = try await readRememberedProfile({ try BrowserCookieSnapshot.make(from: $0, browser: $1) }) else { return nil }
        do { try check(epoch) } catch { try? FileManager.default.removeItem(at: snapshot); throw error }
        return BrowserCopy(folder: snapshot, browser: browser)
    }

    /// Who refreshes the session from the browser: whoever signed in with it. The helper for one from before the app read any itself,
    /// so an update doesn't bring a question from macOS out of nowhere.
    static var reader: BrowserCookieReader.Way { preferences.bool(forKey: PreferenceKey.browserReadByApp) ? .app : .helper }

    /// The remembered profile's cookies now, read by the app itself.
    static func browserJar() async throws -> Data? { try await readRememberedProfile { try BrowserCookieReader.jar(from: $0, browser: $1) }?.0 }

    private static func readRememberedProfile<Value: Sendable>(_ read: @escaping @Sendable (URL, BrowserKind) throws -> Value) async throws -> (Value, BrowserKind)? {
        guard let bookmark = Self.preferences.data(forKey: PreferenceKey.browserProfileBookmark) else { return nil }
        let browser = preferences.string(forKey: PreferenceKey.browserProfileKind).flatMap(BrowserKind.init(rawValue:)) ?? .chrome
        return try await Task.detached(priority: .userInitiated) {
            var stale = false
            let profile = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
            let scoped = profile.startAccessingSecurityScopedResource()
            defer { if scoped { profile.stopAccessingSecurityScopedResource() } }
            return (try read(profile, browser), browser)
        }.value
    }

    func disconnect() {
        // Signed out first, so nothing reacting to the invalidation can still read the session.
        Self.cachedCookies = nil
        Self.preferences.set(true, forKey: PreferenceKey.sessionDisconnected)
        Self.invalidate()
        Self.preferences.removeObject(forKey: PreferenceKey.browserProfileBookmark)
        Self.preferences.removeObject(forKey: PreferenceKey.browserProfileKind)
        Self.preferences.removeObject(forKey: PreferenceKey.browserReadByApp)
        Self.preferences.removeObject(forKey: PreferenceKey.accountName)
        Self.preferences.removeObject(forKey: PreferenceKey.accountHandle)
        Self.preferences.removeObject(forKey: PreferenceKey.browserSessionRefreshedAt)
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

/// A browser's private YouTube-only cookie copy, for the helper to read once.
struct BrowserCopy {
    let folder: URL
    let browser: BrowserKind
}
