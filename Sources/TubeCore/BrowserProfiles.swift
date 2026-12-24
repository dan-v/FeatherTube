import Foundation

/// The browsers a YouTube session can come from, and where each keeps its profiles under `~/Library/Application Support`.
/// Safari has one, in its container, and needs Full Disk Access; only the app's own reader takes it (`BrowserCookies`).
public enum BrowserKind: String, Codable, CaseIterable, Sendable {
    case chrome, arc, brave, edge, vivaldi, chromium, firefox, safari

    /// The ones yt-dlp reads from the app's private copy.
    public static let helperReads = allCases.filter { $0 != .safari }

    public var name: String {
        switch self {
        case .chrome: "Chrome"
        case .arc: "Arc"
        case .brave: "Brave"
        case .edge: "Edge"
        case .vivaldi: "Vivaldi"
        case .chromium: "Chromium"
        case .firefox: "Firefox"
        case .safari: "Safari"
        }
    }

    /// The browser's data folder, relative to Application Support. Chromium browsers keep `Local State` and their profile folders here.
    var dataFolder: String {
        switch self {
        case .chrome: "Google/Chrome"
        case .arc: "Arc/User Data"
        case .brave: "BraveSoftware/Brave-Browser"
        case .edge: "Microsoft Edge"
        case .vivaldi: "Vivaldi"
        case .chromium: "Chromium"
        case .firefox: "Firefox"
        case .safari: "../Containers/com.apple.Safari/Data/Library/Cookies"
        }
    }

    public var bundleID: String {
        switch self {
        case .chrome: "com.google.Chrome"
        case .arc: "company.thebrowser.Browser"
        case .brave: "com.brave.Browser"
        case .edge: "com.microsoft.edgemac"
        case .vivaldi: "com.vivaldi.Vivaldi"
        case .chromium: "org.chromium.Chromium"
        case .firefox: "org.mozilla.firefox"
        case .safari: "com.apple.Safari"
        }
    }

    public var isChromium: Bool { self != .firefox && self != .safari }
    /// The name before " Safe Storage" in the Keychain, where a Chromium browser keeps the password to its cookies.
    public var safeStorage: String { self == .edge ? "Microsoft Edge" : name }

    /// The cookie database inside a profile folder, newest layout first.
    public var cookieFiles: [String] { isChromium ? ["Network/Cookies", "Cookies"] : self == .safari ? ["Cookies.binarycookies"] : ["cookies.sqlite"] }

    /// What the helper calls it in `--cookies-from-browser`. Arc isn't one of the helper's browsers: it reads Arc's profile as
    /// Chrome's and takes the decryption key from Arc's own Keychain item (`helperKeyring`, through the app's helper plugin).
    public var helperBrowser: String {
        switch self {
        case .arc: "chrome"
        default: rawValue
        }
    }

    /// The name before " Safe Storage" in the Keychain, when the helper wouldn't guess it from `helperBrowser`.
    public var helperKeyring: String? { self == .arc ? "Arc" : nil }

    /// The cookie table and the column that names a cookie's host, as the snapshot filters it.
    public var cookieTable: (table: String, host: String, name: String) {
        isChromium ? ("cookies", "host_key", "name") : ("moz_cookies", "host", "name")
    }
}

/// A browser profile, read from the browser's own non-secret metadata: its name and folder. Nothing here opens a cookie store.
public struct BrowserProfile: Hashable, Sendable {
    public let browser: BrowserKind
    public let name: String
    public let directory: URL
    /// The account the browser itself says the profile has, to tell two apart by. Only ever shown.
    public let address: String?

    public init(browser: BrowserKind, name: String, directory: URL, address: String? = nil) {
        self.browser = browser; self.name = name; self.directory = directory; self.address = address
    }

    /// "Chrome · Personal", or "Firefox" for the profile it made by itself and nobody named.
    public var label: String { ["Default", "default-release"].contains(name) ? browser.name : "\(browser.name) · \(name)" }

    public func cookieDatabase(fileManager: FileManager = .default) -> URL? {
        browser.cookieFiles.map { directory.appendingPathComponent($0) }.first { fileManager.fileExists(atPath: $0.path) }
    }
}

public enum BrowserProfiles {
    public static var applicationSupport: URL { AppFolders.browsers }

    /// Every profile with a cookie database, browser by browser in `BrowserKind` order, then by name.
    public static func discover(in applicationSupport: URL = applicationSupport, browsers: [BrowserKind] = BrowserKind.helperReads,
                                fileManager: FileManager = .default) -> [BrowserProfile] {
        browsers.flatMap { kind -> [BrowserProfile] in
            let root = applicationSupport.appendingPathComponent(kind.dataFolder, isDirectory: true)
            let found = switch kind {
            case .safari: [BrowserProfile(browser: kind, name: "Default", directory: root.standardizedFileURL)]
            case .firefox: firefox(root: root, fileManager: fileManager)
            default: chromium(kind, root: root, fileManager: fileManager)
            }
            return found.filter { $0.cookieDatabase(fileManager: fileManager) != nil }.sorted { left, right in
                let order = left.name.localizedStandardCompare(right.name)
                if order == .orderedSame { return left.directory.lastPathComponent < right.directory.lastPathComponent }
                return order == .orderedAscending
            }
        }
    }

    /// The browser a profile folder belongs to, for a folder chosen by hand: the nearest data folder above it that we know.
    public static func browser(for directory: URL, in applicationSupport: URL = applicationSupport) -> BrowserKind? {
        let path = directory.standardizedFileURL.path
        return BrowserKind.helperReads.first { kind in
            path.hasPrefix(applicationSupport.appendingPathComponent(kind.dataFolder).standardizedFileURL.path + "/")
        }
    }

    /// Chromium's profiles: `Default`, `Profile N` and any folder `Local State` names, each labelled with its name there.
    static func chromium(_ kind: BrowserKind, root: URL, fileManager: FileManager) -> [BrowserProfile] {
        let names = (try? Data(contentsOf: root.appendingPathComponent("Local State"))).map(localState) ?? [:]
        let folders = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        return folders.compactMap { folder in
            let key = folder.lastPathComponent
            guard key == "Default" || key.range(of: #"^Profile [0-9]+$"#, options: .regularExpression) != nil || names[key] != nil,
                  (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return BrowserProfile(browser: kind, name: names[key]?.name ?? key, directory: folder, address: names[key]?.address)
        }
    }

    /// Each profile folder's display name and account, from `Local State`'s `profile.info_cache`.
    static func localState(_ data: Data) -> [String: (name: String, address: String?)] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = object["profile"] as? [String: Any], let cache = profile["info_cache"] as? [String: Any] else { return [:] }
        var names: [String: (name: String, address: String?)] = [:]
        for (key, value) in cache {
            guard let name = ((value as? [String: Any])?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            let address = (value as? [String: Any])?["user_name"] as? String
            names[key] = (name, address.flatMap { $0.contains("@") ? $0 : nil })
        }
        return names
    }

    /// Firefox's profiles from `profiles.ini`, or every folder in `Profiles` when it can't be read.
    static func firefox(root: URL, fileManager: FileManager) -> [BrowserProfile] {
        if let text = try? String(contentsOf: root.appendingPathComponent("profiles.ini"), encoding: .utf8) {
            let listed = profilesINI(text).map { entry in
                BrowserProfile(browser: .firefox, name: entry.name,
                               directory: entry.relative ? root.appendingPathComponent(entry.path, isDirectory: true) : URL(fileURLWithPath: entry.path, isDirectory: true))
            }
            if !listed.isEmpty { return listed }
        }
        let folders = (try? fileManager.contentsOfDirectory(at: root.appendingPathComponent("Profiles"), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return folders.map { folder in
            // "abcd1234.default-release" is called "default-release" in Firefox's own profile manager.
            let name = folder.lastPathComponent.split(separator: ".", maxSplits: 1).last.map(String.init) ?? folder.lastPathComponent
            return BrowserProfile(browser: .firefox, name: name, directory: folder)
        }
    }

    /// The `[ProfileN]` sections of Firefox's `profiles.ini`: name, path and whether the path is relative to the ini's folder.
    public static func profilesINI(_ text: String) -> [(name: String, path: String, relative: Bool)] {
        var found: [(name: String, path: String, relative: Bool)] = []
        var section = "", values: [String: String] = [:]
        func close() {
            if section.hasPrefix("Profile"), let path = values["Path"], !path.isEmpty, !path.contains("..") {
                let name = values["Name"].flatMap { $0.isEmpty ? nil : $0 } ?? path
                found.append((name, path, values["IsRelative"] != "0"))
            }
            values = [:]
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                close(); section = String(line.dropFirst().dropLast())
            } else if let equals = line.firstIndex(of: "="), !line.hasPrefix(";"), !line.hasPrefix("#") {
                values[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
        }
        close()
        return found
    }
}
