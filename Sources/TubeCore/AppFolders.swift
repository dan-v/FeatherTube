import Foundation

/// Where the app keeps its files. A debug run can point at a private home so it never touches real data.
public enum AppFolders {
    public static let name = "FeatherTube"

    private static let developmentHome: URL? = {
        #if DEBUG || DEV_HARNESS
        // A test run keeps everything in a folder of its own, so no test can touch real data by forgetting to say where.
        if CommandLine.arguments.contains("--test-bundle-path") {
            return FileManager.default.temporaryDirectory.appendingPathComponent("\(name) tests \(getpid())", isDirectory: true)
        }
        return CommandLine.arguments.first { $0.hasPrefix("--dev-home=") }.map { URL(fileURLWithPath: String($0.dropFirst("--dev-home=".count))) }
        #else
        nil
        #endif
    }()

    /// A private development home is in use, so nothing may touch real data, the Keychain included.
    public static var usesDevelopmentHome: Bool { developmentHome != nil }

    public static var support: URL {
        developmentHome?.appendingPathComponent("Application Support", isDirectory: true)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
    }

    public static var caches: URL {
        developmentHome?.appendingPathComponent("Caches", isDirectory: true)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
    }

    /// Where the browsers keep their profiles. A development home has made-up ones of its own, so no test or trial opens a real
    /// browser's files; `--real-browsers` is for trying a real sign-in in one.
    public static var browsersAreMadeUp: Bool { usesDevelopmentHome && !CommandLine.arguments.contains("--real-browsers") }
    public static var browsers: URL {
        browsersAreMadeUp ? support.deletingLastPathComponent().appendingPathComponent("Browsers", isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    static let claimFile = ".in-use"

    /// A running copy holds this folder.
    static func isClaimed(_ folder: URL) -> Bool {
        let descriptor = open(folder.appendingPathComponent(claimFile).path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }   // and with it the lock, if that's how it was free
        return flock(descriptor, LOCK_EX | LOCK_NB) != 0
    }

    /// Claims the data folder for this process for as long as it runs: each copy goes by what it read at launch, so a second
    /// one on the same files (a `swift run` beside the installed app) would save its queue and places over the first one's.
    /// Nil when it's ours; otherwise the process ID of the copy that holds it (0 if it can't be told).
    public static func claimSupportFolder(at folder: URL = support) -> pid_t? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent(claimFile).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }   // can't tell: don't stop the app over it
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let owner = (try? String(contentsOfFile: path, encoding: .utf8)).flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
            close(descriptor)
            return owner
        }
        // Held until the process ends (the kernel lets go then, even after a crash); the ID tells a second copy whom to show.
        ftruncate(descriptor, 0)
        let id = "\(getpid())\n"
        _ = id.withCString { write(descriptor, $0, strlen($0)) }
        heldClaim = descriptor
        return nil
    }
    nonisolated(unsafe) private static var heldClaim: Int32 = -1

    /// Atomically, and readable by this user alone.
    public static func writePrivate(_ data: Data, to url: URL, options: Data.WritingOptions = []) throws {
        var options = options
        // A protected file can't be read back while the Mac is locked, when tests and trials still run.
        if usesDevelopmentHome { options.remove(.completeFileProtectionUnlessOpen) }
        try data.write(to: url, options: options.union(.atomic))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
