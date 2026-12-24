import Foundation
import Testing
import TubeCore
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite final class BackupTests {
    /// One Mac: its stores in a folder of their own.
    @MainActor struct Mac {
        let folder = TestMedia.folder.appending(path: "\(UUID())")
        let playback: PlaybackLibrary, personal: PersonalLibrary, library: Library
        init(damaged: Bool = false) {
            if damaged {
                try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try! Data("damaged".utf8).write(to: folder.appending(path: HistoryStore.fileName))
            }
            let store = HistoryStore(folder: folder)
            playback = PlaybackLibrary(store: store); personal = PersonalLibrary(store: store)
            library = Library(cacheURL: folder.appending(path: "feeds"), account: FakeAccount(), makeResolver: { FakeFeeds() })
        }
        /// What each restore put aside.
        var kept: [URL] { (try? FileManager.default.contentsOfDirectory(at: folder.appending(path: "Restore Backups"), includingPropertiesForKeys: nil)) ?? [] }
        /// As the next launch reads it.
        func reopened() -> HistoryStore.Contents { playback.flush(); return HistoryStore(folder: folder).load().contents }
    }

    let suite = "backup tests \(UUID())"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: suite)! }
    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    let creator = Channel.sample(1), hidden = Channel.sample(2)
    let video = FeedVideo.sample(1), another = FeedVideo.sample(2)

    func export(_ mac: Mac) throws -> Data { try mac.personal.backupData(playback: mac.playback, library: mac.library, defaults: defaults) }
    func restore(_ data: Data, to mac: Mac, merge: Bool) throws {
        try mac.personal.restoreData(data, playback: mac.playback, library: mac.library, merge: merge, defaults: defaults, beforeRestore: {})
    }
    func filledMac() throws -> Mac {
        let mac = Mac()
        try mac.library.restoreChannels([creator, hidden], merge: false)
        mac.personal.setHidden(hidden, hidden: true)
        mac.playback.enqueue(video); mac.playback.recordWatch(video, seconds: 33); mac.playback.dismiss([FeedVideo.sample(9).id])
        return mac
    }
    /// The export with something changed in it, as an older version or a damaged file would have it.
    func altered(_ data: Data, _ change: (inout [String: Any]) throws -> Void) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }
    func preference(_ value: Any) throws -> String {
        try PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0).base64EncodedString()
    }

    @Test func everythingComesBackTheSame() throws {
        let preferences: [String: Any] = [
            "maxHeight": 1440, "playbackRate": 1.5, "volume": 0.5, "channelRates": [creator.id: 1.25], "captionsOn": true, "captionsTrack": "en",
            CaptionPreference.rewindKey: 15, "preferredAudioLanguage": "fr", "evenVolume": true, "cardWidth": 256.0,
            "continuesQueue": false, "sponsorBlockEnabled": true, "skipCategories": ["outro", "sponsor"]]
        #expect(Set(preferences.keys) == Set(BackupPreferences.keys), "every preference a backup carries is checked here")
        for (key, value) in preferences { defaults.set(value, forKey: key) }
        let source = try filledMac(), data = try export(source), target = Mac()
        for key in preferences.keys { defaults.removeObject(forKey: key) }
        for merge in [false, true] {   // the second time nothing doubles
            try restore(data, to: target, merge: merge)
            #expect(target.personal.state.hiddenChannels == [hidden] && target.playback.state.history == source.playback.state.history)
            #expect(target.playback.queue == [video] && target.playback.isDismissed(FeedVideo.sample(9).id))
            #expect(Set(target.library.channels) == [creator, hidden])
        }
        for (key, value) in preferences { #expect((defaults.object(forKey: key) as? NSObject)?.isEqual(value) == true, Comment(rawValue: key)) }
        let next = target.reopened()
        #expect(next.playback.history == source.playback.state.history && next.playback.queue == [video] && next.personal.hiddenChannels == [hidden])
    }

    @Test func aMergeAddsToWhatIsHere() throws {
        let data = try export(filledMac()), mac = Mac()
        mac.personal.setHidden(creator, hidden: true)
        mac.playback.enqueue(another); mac.playback.recordWatch(another, seconds: 9)
        try restore(data, to: mac, merge: true)
        #expect(mac.personal.state.hiddenChannels == [creator, hidden] && mac.playback.queue == [another, video])
        #expect(mac.playback.resumePosition(for: another.id) == 9 && mac.playback.resumePosition(for: video.id) == 33)
        #expect(mac.reopened().playback.history.count == 2)
    }

    @Test func aReplacedStoreIsKept() throws {
        let data = try export(filledMac()), mac = Mac()
        mac.playback.recordWatch(another, seconds: 99)
        try restore(data, to: mac, merge: false)
        #expect(mac.playback.history.map(\.id) == [video.id] && mac.kept.count == 1)
        #expect(HistoryStore(folder: mac.kept[0]).load().contents.playback.history.map(\.id) == [another.id])
    }

    /// Exported before the 16 December trim: the keys of what has gone are ignored.
    @Test func anOldExportRestores() throws {
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(video)), id = creator.id
        let data = try altered(export(filledMac())) { object in
            var personal = object["personal"] as! [String: Any]
            personal["moments"] = [[String: Any]]()
            personal["groups"] = [["id": UUID().uuidString, "name": "Science", "channelIDs": [id]]]
            personal["favorites"] = [["id": id, "title": "Creator"]]
            personal["channelRules"] = [id: ["notifies": true, "downloadsNewest": 3, "introSkip": 15]]
            personal["collections"] = [["id": UUID().uuidString, "name": "Picks", "videos": [saved]]]
            object["personal"] = personal
            var playback = object["playback"] as! [String: Any]
            playback["queueLimit"] = 500; playback["historyLimit"] = 500; playback["dismissed"] = nil
            object["playback"] = playback
        }
        let mac = Mac()
        for merge in [false, true] {
            try restore(data, to: mac, merge: merge)
            #expect(mac.personal.state.hiddenChannels == [hidden] && mac.playback.queue == [video] && mac.playback.history.count == 1)
        }
    }

    @Test func aMergeKeepsThisMacsPreferences() throws {
        defaults.set(["intro", "sponsor"], forKey: "skipCategories")
        defaults.set([creator.id: 1.5, hidden.id: 2.0], forKey: "channelRates")
        let mac = try filledMac(), data = try export(mac)
        defaults.set(["outro"], forKey: "skipCategories")
        defaults.set([creator.id: 1.25], forKey: "channelRates")
        try restore(data, to: mac, merge: true)
        #expect(defaults.stringArray(forKey: "skipCategories") == ["outro"])
        #expect(defaults.dictionary(forKey: "channelRates") as? [String: Double] == [creator.id: 1.25, hidden.id: 2.0], "speeds are a collection: the backup's fill in")
        try restore(data, to: mac, merge: false)
        #expect(defaults.stringArray(forKey: "skipCategories") == ["intro", "sponsor"])
    }

    @Test func aBackupThatIsNotRightChangesNothing() throws {
        defaults.set(["intro"], forKey: "skipCategories")
        let mac = try filledMac(), good = try export(mac), before = mac.playback.state
        var bad: [(String, Data)] = [("empty", Data("{}".utf8)), ("not JSON", Data("{".utf8))]
        bad.append(("no version", try altered(good) { $0["version"] = nil }))
        bad.append(("a newer version", try altered(good) { $0["version"] = 2 }))
        bad.append(("no history", try altered(good) { $0["playback"] = [String: Any]() }))
        bad.append(("a bad channel", try altered(good) { $0["channels"] = [["id": "invalid", "title": "x"]] }))
        for (key, value) in [("skipCategories", ["bogus"]), ("skipCategories", "sponsor"), ("volume", true), ("maxHeight", 5)] as [(String, Any)] {
            let encoded = try preference(value)
            bad.append(("\(key) \(value)", try altered(good) { $0["preferences"] = [key: encoded] }))
        }
        for (what, data) in bad {
            for merge in [false, true] { #expect(throws: (any Error).self, Comment(rawValue: what)) { try restore(data, to: mac, merge: merge) } }
        }
        #expect(mac.playback.state.history == before.history && mac.playback.queue == before.queue && mac.personal.state.hiddenChannels == [hidden])
        #expect(defaults.stringArray(forKey: "skipCategories") == ["intro"] && mac.kept.isEmpty, "refused before anything moved")
    }

    @Test func aPreferenceThisVersionDoesNotKnowIsIgnored() throws {
        let encoded = try preference(false), mac = Mac()
        try restore(altered(export(filledMac())) { $0["preferences"] = ["sessionDisconnected": encoded] }, to: mac, merge: false)
        #expect(defaults.object(forKey: "sessionDisconnected") == nil)
    }

    @Test func entriesThatCannotBeReadAreCounted() throws {
        let mac = Mac()
        let data = try altered(export(filledMac())) { object in
            var playback = object["playback"] as! [String: Any]
            playback["history"] = (playback["history"] as! [Any]) + [["video": "nonsense"], 12]
            object["playback"] = playback
        }
        #expect(try mac.personal.restoreData(data, playback: mac.playback, library: mac.library, merge: true, defaults: defaults, beforeRestore: {}) == 2)
        #expect(mac.playback.history.count == 1)
    }

    /// The disk refuses: memory, store and channels are as they were.
    @Test func aRestoreThatCannotBeWrittenChangesNothing() throws {
        let data = try export(filledMac()), mac = Mac()
        mac.playback.recordWatch(another, seconds: 99); mac.playback.flush()
        try Data("in the way".utf8).write(to: mac.folder.appending(path: "Restore Backups"))
        #expect(throws: (any Error).self) { try restore(data, to: mac, merge: false) }
        #expect(mac.playback.history.map(\.id) == [another.id] && mac.playback.queue.isEmpty && mac.personal.state.hiddenChannels.isEmpty && mac.library.channels.isEmpty)
        #expect(mac.reopened().playback.history.map(\.id) == [another.id])
    }

    @Test func aRestoreEndsATimeOfNotSaving() throws {
        let data = try export(filledMac()), mac = Mac(damaged: true)
        #expect(mac.playback.unreadableFile != nil)
        try restore(data, to: mac, merge: false)
        #expect(mac.playback.unreadableFile == nil && mac.playback.error == nil)
        #expect(mac.reopened().playback.queue == [video])
        #expect(try Data(contentsOf: mac.kept[0].appending(path: HistoryStore.fileName)) == Data("damaged".utf8))
    }

    /// Every value the app's own controls can set is one a backup accepts.
    @Test func whatSettingsCanStoreIsAccepted() throws {
        for width in CardSize.steps { try BackupPreferences.validate("cardWidth", width) }
        for rate in PlayerModel.playbackRates { try BackupPreferences.validate("playbackRate", rate) }
    }

    // MARK: Daily copies

    @Test func aDayGetsOneCopyAndSevenAreKept() throws {
        let mac = Mac(), daily = mac.folder.appending(path: "Daily Backups"), start = Date(timeIntervalSince1970: 1_800_000_000)
        mac.playback.recordWatch(video, seconds: 50)
        for day in 0..<9 {
            mac.playback.recordWatch(video, seconds: 100 + Double(day)); mac.playback.flush()
            AutomaticBackup.runIfDue(in: mac.folder, now: start + Double(day) * 86_400)
        }
        mac.playback.recordWatch(video, seconds: 400); mac.playback.flush()
        AutomaticBackup.runIfDue(in: mac.folder, now: start + 8 * 86_400)
        let days = try FileManager.default.contentsOfDirectory(atPath: daily.path).sorted()
        #expect(days.count == 7)
        let last = HistoryStore(folder: daily.appending(path: days[6])).load().contents.playback
        #expect(last.resumePosition(for: video.id) == 108, "the day's first copy, whole")
    }

    /// A copy cut short, by a crash or the power, mustn't pass for its day's: when the day's folder appears, all of it is there.
    @Test func aDaysCopyIsThereOnlyOnceItIsWhole() async throws {
        let mac = Mac(), daily = mac.folder.appending(path: "Daily Backups"), manager = FileManager.default, support = mac.folder, today = Date()
        for n in 1...3_000 { mac.playback.recordWatch(.sample(n), seconds: 50) }
        mac.playback.flush()
        // What a crash left.
        let left = daily.appending(path: "Unfinished")
        try manager.createDirectory(at: left, withIntermediateDirectories: true)
        try Data("cut short".utf8).write(to: left.appending(path: HistoryStore.fileName))
        let day = daily.appending(path: DailyBackups.name(for: today)).path, copy = day + "/" + HistoryStore.fileName
        func size() -> Int? { (try? manager.attributesOfItem(atPath: copy))?[.size] as? Int }

        let copying = Task.detached { AutomaticBackup.runIfDue(in: support, now: today) == nil }, limit = Date() + 15
        while !manager.fileExists(atPath: day), Date() < limit {}
        let atFirst = size()
        #expect(await copying.value)
        #expect(atFirst != nil && atFirst == size())
        #expect(try manager.contentsOfDirectory(atPath: daily.path) == [DailyBackups.name(for: today)])
    }

    /// The good copies are all there is of a history that went missing, however long nobody notices.
    @Test func aStoreThatWentMissingKeepsItsCopies() throws {
        let mac = Mac(), daily = mac.folder.appending(path: "Daily Backups"), today = Date()
        mac.playback.recordWatch(video, seconds: 50); mac.playback.flush()
        for day in -7 ... -1 { AutomaticBackup.runIfDue(in: mac.folder, now: today + Double(day) * 86_400) }
        for name in try FileManager.default.contentsOfDirectory(atPath: mac.folder.path) where name.hasPrefix(HistoryStore.fileName) {
            try FileManager.default.removeItem(at: mac.folder.appending(path: name))
        }
        let store = HistoryStore(folder: mac.folder), playback = PlaybackLibrary(store: store), personal = PersonalLibrary(store: store)
        #expect(playback.error?.contains("Daily Backups") == true && playback.unreadableFile == nil)
        for day in 0...20 { AutomaticBackup.runIfDue(in: mac.folder, now: today + Double(day) * 86_400) }
        var days = try FileManager.default.contentsOfDirectory(atPath: daily.path).sorted()
        #expect(days.count >= 14 && days[0] == DailyBackups.name(for: today - 7 * 86_400))

        playback.recordWatch(another, seconds: 9)
        let copy = daily.appending(path: days[6]).appending(path: HistoryStore.fileName)
        #expect(try personal.restoreFile(copy, playback: playback, library: mac.library, merge: true, beforeRestore: {}) == 0)
        #expect(playback.resumePosition(for: video.id) == 50 && playback.resumePosition(for: another.id) == 9 && playback.error == nil)
        playback.flush()
        AutomaticBackup.runIfDue(in: mac.folder, now: today + 21 * 86_400)
        days = try FileManager.default.contentsOfDirectory(atPath: daily.path)
        #expect(days.count == 7, "found again: seven days, as before")
    }

    /// Replacing with a copy leaves what a copy doesn't have.
    @Test func aCopyReplacesHistoryAndLeavesTheChannels() throws {
        let source = try filledMac(), mac = Mac()
        source.playback.flush()
        try mac.library.restoreChannels([creator], merge: false)
        mac.playback.recordWatch(another, seconds: 9)
        _ = try mac.personal.restoreFile(source.folder.appending(path: HistoryStore.fileName), playback: mac.playback, library: mac.library, merge: false, beforeRestore: {})
        let next = mac.reopened()
        #expect(next.playback.history == source.playback.state.history && next.playback.queue == [video] && next.personal.hiddenChannels == [hidden])
        #expect(mac.library.channels == [creator] && mac.kept.count == 1)
    }

    @Test func aStoreThatCannotBeCopiedSaysSoOnce() async throws {
        let mac = Mac()
        mac.playback.flush()
        let file = mac.folder.appending(path: HistoryStore.fileName)
        try Data("damaged".utf8).write(to: file)
        AutomaticBackup.runIfDue(in: mac.folder)
        await until({ mac.playback.error?.contains("damaged") == true })
        mac.playback.error = nil
        AutomaticBackup.runIfDue(in: mac.folder)
        try await Task.sleep(for: .milliseconds(50))
        #expect(mac.playback.error == nil)
    }

    /// A folder that can't be written stands for a full disk: without a word, days without a copy would only be found out when one's needed.
    @Test func copiesThatHaveStoppedAreSaidWithTheReason() throws {
        let mac = Mac(), daily = mac.folder.appending(path: "Daily Backups"), today = Date(), manager = FileManager.default
        func trouble(_ days: Double) -> String? { AutomaticBackup.trouble(in: mac.folder, now: today + days * 86_400) }
        mac.playback.recordWatch(video, seconds: 50); mac.playback.flush()
        #expect(trouble(0) == nil && AutomaticBackup.runIfDue(in: mac.folder, now: today) == nil)
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: daily.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: daily.path) }
        #expect(AutomaticBackup.runIfDue(in: mac.folder, now: today + 86_400) != nil && trouble(3) == nil, "a day or two missed is no matter")
        let said = try #require(trouble(5)), year = String(DailyBackups.name(for: today).prefix(4))
        #expect(said.contains(year) && said.contains("permission"), "\(said)")
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: daily.path)
        #expect(trouble(5) == nil, "tried again, and made")
    }

    @Test func aDamagedStoreNeverPushesOutAGoodCopy() throws {
        let mac = Mac(damaged: true), daily = mac.folder.appending(path: "Daily Backups")
        for day in 1...8 { try FileManager.default.createDirectory(at: daily.appending(path: "2026-01-0\(day)"), withIntermediateDirectories: true) }
        AutomaticBackup.runIfDue(in: mac.folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: daily.path).count == 8)
    }
}
