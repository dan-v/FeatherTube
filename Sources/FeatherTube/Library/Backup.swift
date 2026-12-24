import AppKit
import TubeCore
import UniformTypeIdentifiers

/// Settings' Export and Restore: history, queue, dismissed videos, hidden channels, the channel list and preferences as one JSON file, the
/// same since version 1 of it. Restore also takes a copy of `history.sqlite`: a daily one, or one an earlier restore set aside.
extension PersonalLibrary {
    fileprivate struct Backup<Playback> {
        var version = 1
        var personal: PersonalState
        let playback: Playback
        let channels: [Channel]
        let preferences: [String: Data]
    }
    /// What each restore replaced, a folder apiece.
    private var restoreBackups: URL { store.url.deletingLastPathComponent().appendingPathComponent("Restore Backups", isDirectory: true) }
    func revealRestoreBackups() {
        // Doesn't exist until the first restore, and opening a missing folder does nothing at all.
        let folder = restoreBackups
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            NSWorkspace.shared.open(folder)
        } catch { self.error = "Couldn’t open the folder: \(error.localizedDescription)" }
    }
    func backupData(playback: PlaybackLibrary, library: Library, defaults: UserDefaults = .standard) throws -> Data {
        var preferences: [String: Data] = [:]
        for key in BackupPreferences.keys {
            if let value = defaults.object(forKey: key) {
                preferences[key] = try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
            }
        }
        return try JSONEncoder().encode(Backup(personal: state, playback: playback.state, channels: library.channels, preferences: preferences))
    }
    /// Room for a million videos: history has no limit, and whatever was exported must restore.
    static let largestBackup = 512_000_000
    /// What happened, for Settings to say beside the buttons (the window's notice may not be in sight): nil if cancelled.
    enum BackupOutcome { case done(String), failed(String) }

    func exportBackup(playback: PlaybackLibrary, library: Library) -> BackupOutcome? {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "FeatherTube Backup.json"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try AppFolders.writePrivate(try backupData(playback: playback, library: library), to: url)
            return .done("Exported to \(url.lastPathComponent).")
        } catch {
            self.error = "Couldn’t export the backup: \(error.localizedDescription)"
            return .failed(self.error!)
        }
    }
    func importBackup(playback: PlaybackLibrary, library: Library, merge: Bool, beforeRestore: () -> Void) -> BackupOutcome? {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, UTType(filenameExtension: "sqlite")].compactMap { $0 }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            let unreadable = try restoreFile(url, playback: playback, library: library, merge: merge, beforeRestore: beforeRestore)
            let done = merge ? "Merged \(url.lastPathComponent) with this Mac." : "Restored \(url.lastPathComponent); the files it replaced are kept."
            return .done(unreadable == 0 ? done : "\(done) \(unreadable) of its entries couldn’t be read.")
        } catch {
            self.error = "Couldn’t restore the backup: \(error.localizedDescription)"
            return .failed(self.error!)
        }
    }
    /// Returns how many of the backup's entries couldn't be read. `beforeRestore` runs once the backup is known to be good, right before
    /// anything is replaced.
    func restoreFile(_ url: URL, playback: PlaybackLibrary, library: Library, merge: Bool, beforeRestore: () -> Void) throws -> Int {
        if url.pathExtension == "sqlite" {
            // It has no channel list or preferences: this Mac's stay.
            let copy = try HistoryStore.read(url)
            beforeRestore()
            try put(copy, in: playback, merge: merge)
            return 0
        }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        return try restoreData(try handle.read(upToCount: Self.largestBackup + 1) ?? Data(), playback: playback, library: library, merge: merge, beforeRestore: beforeRestore)
    }
    private func put(_ incoming: HistoryStore.Contents, in playback: PlaybackLibrary, merge: Bool) throws {
        let new = merge ? HistoryStore.Contents(playback: playback.state, personal: state).merged(with: incoming) : incoming
        do { try store.replace(with: new, merged: merge, keepingOldIn: restoreBackups.appendingPathComponent(UUID().uuidString)) }
        catch { throw AppFailure(message: "Nothing was changed. \(error.localizedDescription)") }
        playback.adopt(new.playback); adopt(new.personal)
        error = nil
    }
    @discardableResult
    func restoreData(_ data: Data, playback: PlaybackLibrary, library: Library, merge: Bool, defaults: UserDefaults = .standard, beforeRestore: () -> Void) throws -> Int {
        guard data.count <= Self.largestBackup else { throw AppFailure(message: "This backup is too large.") }
        var backup = try JSONDecoder().decode(Backup<PlaybackState.Saved>.self, from: data)
        guard backup.version == 1 else { throw AppFailure(message: "This backup uses a newer format.") }
        guard backup.playback.listsHistory else { throw AppFailure(message: "This backup has no history in it.") }
        backup.personal.validate()
        guard backup.channels.allSatisfy({ Channel.isValidID($0.id) }) else { throw AppFailure(message: "The backup has invalid channels.") }
        let preferences = try backup.preferences.filter { BackupPreferences.keys.contains($0.key) }.mapValues { bytes -> Any in
            guard bytes.count < 100_000, let object = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any], let value = object["value"] else { throw AppFailure(message: "The backup has invalid preferences.") }
            return value
        }
        for (key, value) in preferences {
            do { try BackupPreferences.validate(key, value) }
            catch let invalid as BackupPreferences.Invalid { throw AppFailure(message: invalid.message) }
        }
        beforeRestore(); library.prepareForRestore()
        try put(HistoryStore.Contents(playback: backup.playback.state, personal: backup.personal), in: playback, merge: merge)
        try library.restoreChannels(backup.channels, merge: merge)
        error = nil
        if !merge { for (key, value) in preferences { defaults.set(value, forKey: key) } }
        else if let rates = preferences[PreferenceKey.channelRates] as? [String: NSNumber] {
            let current = defaults.dictionary(forKey: PreferenceKey.channelRates) as? [String: NSNumber] ?? [:]
            defaults.set(BackupPreferences.mergedChannelRates(current: current, backup: rates), forKey: PreferenceKey.channelRates)
        }
        return backup.playback.unreadable
    }
}
/// Written with the state itself, read so that what's unreadable in it is counted.
extension PersonalLibrary.Backup: Encodable where Playback: Encodable {}
extension PersonalLibrary.Backup: Decodable where Playback: Decodable {}
