import Foundation

/// What the app was called before, and bringing over what it kept under that name: history, Up Next, settings and window frames.
/// Everything is copied and the earlier folder is left as it was, so the earlier app still opens on it. The sign-in is a Keychain
/// item, which the session brings over itself when it's first looked for.
public enum EarlierName {
    public static let folder = "YouTube Lite", bundleID = "personal.YouTubeLite", scheme = "youtubelite"

    public enum Failure: LocalizedError, Equatable {
        case inUse, notCopied(String)
        public var errorDescription: String? {
            switch self {
            case .inUse: "Quit \(EarlierName.folder) first. \(AppFolders.name) then brings over your history, settings and sign-in."
            case .notCopied(let reason): "Your history from \(EarlierName.folder) couldn’t be brought over: \(reason) It’s safe where it was, and tried again next time."
            }
        }
    }

    /// Before anything claims the new folder or opens a file in it. Starting without the earlier history would look like losing it,
    /// and what was then watched would be in its way, so a failure is for the launch to stop on.
    public static func bringFolder(from earlier: URL, to new: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: earlier.path), !files.fileExists(atPath: new.path) else { return }
        guard !AppFolders.isClaimed(earlier) else { throw Failure.inUse }
        // Under a name of its own until it's whole: a copy that was cut short is started again.
        let arriving = new.deletingLastPathComponent().appendingPathComponent(new.lastPathComponent + ".arriving", isDirectory: true)
        do {
            if files.fileExists(atPath: arriving.path) { try files.removeItem(at: arriving) }
            try files.copyItem(at: earlier, to: arriving)
            try? files.removeItem(at: arriving.appendingPathComponent(AppFolders.claimFile))
            try files.moveItem(at: arriving, to: new)
        } catch { throw Failure.notCopied(error.localizedDescription) }
    }

    /// Once: what's changed or removed here since stays so.
    public static func bringPreferences(_ earlier: [String: Any]?, to preferences: UserDefaults) {
        let done = "broughtFromEarlierName"
        guard !preferences.bool(forKey: done) else { return }
        for (key, value) in earlier ?? [:] { preferences.set(value, forKey: key) }
        preferences.set(true, forKey: done)
    }
}
