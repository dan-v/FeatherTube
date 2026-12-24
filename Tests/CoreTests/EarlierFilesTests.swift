import Foundation
import Testing
@testable import TubeCore

/// `playback.json` and `personal.json` brought into the store: once, whole, and never changed themselves.
@Suite struct EarlierFilesTests {
    let folder = ScratchFolder()
    var playbackFile: URL { folder.file("playback.json") }
    let hidden = Channel(id: "UC" + String(repeating: "h", count: 22), title: "Hidden")

    func store() -> HistoryStore { HistoryStore(folder: folder.url) }
    func opened() -> (contents: HistoryStore.Contents, condition: HistoryStore.Condition) { store().load() }

    /// The files as the app before this one wrote them.
    @discardableResult
    func writeFiles(records: Int = 30) throws -> PlaybackState {
        var state = PlaybackState(queue: (1...7).map { .sample($0) }, history: (0..<records).map { .sample($0) })
        state.recordWatch(.sample(3), seconds: 600, completed: true, at: Date(timeIntervalSince1970: 1_800_000_000.25))
        state.recordWatch(.sample(3), seconds: 200, at: Date(timeIntervalSince1970: 1_800_000_100.75))
        state.dismiss([FeedVideo.sample(90).id, FeedVideo.sample(91).id])
        try JSONEncoder().encode(state).write(to: playbackFile)
        var personal = PersonalState(); personal.hiddenChannels = [hidden]
        try JSONEncoder().encode(personal).write(to: folder.file("personal.json"))
        return state
    }
    func originals() throws -> [Data] { try ["playback.json", "personal.json"].map { try Data(contentsOf: folder.file($0)) } }

    func expectSame(_ contents: HistoryStore.Contents, as state: PlaybackState, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(contents.playback.history == state.history, sourceLocation: sourceLocation)
        #expect(contents.playback.queue == state.queue && contents.playback.dismissed == state.dismissed, sourceLocation: sourceLocation)
        #expect(contents.personal.hiddenChannels == [hidden], sourceLocation: sourceLocation)
    }

    @Test func everythingComesOverAndTheFilesStay() throws {
        let state = try writeFiles(), before = try originals()
        let first = opened()
        expectSame(first.contents, as: state)
        #expect(first.condition == .init())
        #expect(first.contents.playback.resumePosition(for: FeedVideo.sample(3).id) == 200 && first.contents.playback.isWatched(FeedVideo.sample(3).id))
        expectSame(opened().contents, as: state)
        #expect(try originals() == before)
    }

    /// Once: what was removed since doesn't come back from the file at the next launch.
    @Test func theyAreReadOnce() throws {
        try writeFiles()
        do {
            let store = store()
            _ = store.load()
            store.save(.forgotten(id: FeedVideo.sample(3).id)); store.save(.queue([])); store.save(.shown(id: hidden.id)); store.flush()
        }
        let next = opened().contents
        #expect(next.playback.record(for: FeedVideo.sample(3).id) == nil && next.playback.queue.isEmpty && next.personal.hiddenChannels.isEmpty)
    }

    @Test(arguments: ["{}", #"{"queue":[],"history":[]}"#, #"{"queue":[],"history":[],"dismissed":[],"historyLimit":500}"#])
    func emptyFiles(_ text: String) {
        folder.write(text, to: "playback.json"); folder.write(#"{"hiddenChannels":[]}"#, to: "personal.json")
        let (contents, condition) = opened()
        #expect(contents.playback.history.isEmpty && contents.playback.queue.isEmpty && condition == .init())
    }

    @Test func tensOfThousandsOfRecords() throws {
        let state = try writeFiles(records: 40_000), before = try originals()
        expectSame(opened().contents, as: state)
        expectSame(opened().contents, as: state)
        #expect(try originals() == before)
    }

    // MARK: Files that can't be read

    @Test(arguments: [0, 1, 400, 5_000])
    func aTruncatedFileIsKeptAndSaidOnce(_ length: Int) throws {
        try writeFiles()
        try Data(contentsOf: playbackFile).prefix(length).write(to: playbackFile)
        let before = try originals()
        do {
            let store = store(), (contents, condition) = store.load()
            #expect(contents.playback.history.isEmpty && contents.personal.hiddenChannels == [hidden], "the other file still comes over")
            #expect(condition.message?.contains("playback.json is damaged") == true)
            #expect(condition.unsaved == nil, "new history has somewhere to go, so it's saved")
            store.save(.watched(.sample(500))); store.flush()
        }
        let next = opened()
        #expect(next.contents.playback.history.count == 1 && next.condition == .init())
        #expect(try originals() == before)
    }

    /// A daily copy put in a damaged file's place is taken up, beside what was watched since.
    @Test func aGoodCopyPutInItsPlaceComesOver() throws {
        let state = try writeFiles(), good = try Data(contentsOf: playbackFile)
        folder.write("{broken", to: "playback.json")
        do { let store = store(); _ = store.load(); store.save(.watched(.sample(500, seconds: 77))); store.flush() }
        try good.write(to: playbackFile)
        let playback = opened().contents.playback
        #expect(playback.history.count == state.history.count + 1 && playback.resumePosition(for: FeedVideo.sample(500).id) == 77)
        #expect(playback.queue == state.queue)
    }

    @Test func oneDamagedEntryIsCountedAndLeftOut() throws {
        let state = try writeFiles()
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: playbackFile)) as? [String: Any])
        var history = try #require(json["history"] as? [Any]), queue = try #require(json["queue"] as? [Any])
        history.insert(["video": "nonsense"], at: 4); queue.insert(12, at: 0)
        json["history"] = history; json["queue"] = queue
        try JSONSerialization.data(withJSONObject: json).write(to: playbackFile)
        let first = opened()
        expectSame(first.contents, as: state)
        #expect(first.condition.message?.hasPrefix("2 entries") == true && first.condition.unsaved == nil)
        #expect(opened().condition == .init())
    }

    /// Locked rather than damaged: tried again, and what happened meanwhile stays.
    @Test func aFileThatCannotBeReadYetComesOverLater() throws {
        let state = try writeFiles()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: playbackFile.path)
        let store = store(), (contents, condition) = store.load()
        #expect(contents.playback.history.isEmpty && condition.retries && condition.message != nil && condition.unsaved == nil)
        var mine = contents
        mine.playback.recordWatch(.sample(500), seconds: 50, at: Date(timeIntervalSince1970: 1_900_000_000))
        store.save(.watched(mine.playback.history[0]))
        #expect(store.retry(mine: mine) == nil, "still locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: playbackFile.path)
        let recovered = try #require(store.retry(mine: mine))
        #expect(recovered.condition == .init() && recovered.contents.playback.history.count == state.history.count + 1)
        #expect(recovered.contents.playback.history.first?.id == FeedVideo.sample(500).id && recovered.contents.playback.queue == state.queue)
        #expect(opened().contents.playback.history.count == state.history.count + 1)
    }

    // MARK: Stopped part way

    /// Killed just before the import is made permanent: the next launch finds an empty store and the files, and does it all.
    @Test func aKillDuringTheImportStartsItOver() throws {
        let state = try writeFiles(), original = folder.url, after = ScratchFolder()
        _ = HistoryStore(url: folder.file(HistoryStore.fileName), earlierFilesIn: original) {
            for name in try FileManager.default.contentsOfDirectory(atPath: original.path) where !name.hasSuffix("-shm") {
                try FileManager.default.copyItem(at: original.appending(path: name), to: after.file(name))
            }
        }.load()
        #expect(FileManager.default.fileExists(atPath: after.file(HistoryStore.fileName).path))
        let next = HistoryStore(folder: after.url).load()
        expectSame(next.contents, as: state)
        #expect(next.condition == .init())
    }

    struct Stopped: Error {}

    /// It fails (a full disk, a check that doesn't hold): what was read shows, nothing is half there, and nothing new is saved where
    /// the old isn't.
    @Test func anImportThatFailsLeavesTheStoreAsItWas() throws {
        let state = try writeFiles(), before = try originals()
        let store = HistoryStore(url: folder.file(HistoryStore.fileName), earlierFilesIn: folder.url) { throw Stopped() }
        let (contents, condition) = store.load()
        expectSame(contents, as: state)
        #expect(condition.unsaved == playbackFile && condition.message != nil && condition.retries)
        store.save(.watched(.sample(500))); store.flush()
        #expect(store.retry(mine: contents) == nil)
        #expect(try originals() == before)
        expectSame(opened().contents, as: state)
    }

    /// The store was open and saving, and only one file was locked; it unlocks, and bringing it over fails. Saving goes on.
    @Test func aLateImportThatFailsDoesNotStopSaving() throws {
        try writeFiles()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: playbackFile.path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.file("personal.json").path)
        let store = HistoryStore(url: folder.file(HistoryStore.fileName), earlierFilesIn: folder.url) { throw Stopped() }
        var mine = store.load().contents
        mine.playback.enqueue(.sample(500)); store.save(.queue(mine.playback.queue))
        for name in ["playback.json", "personal.json"] { try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.file(name).path) }
        #expect(store.retry(mine: mine) == nil)
        mine.playback.enqueue(.sample(501)); store.save(.queue(mine.playback.queue)); store.save(.watched(.sample(502))); store.flush()
        let kept = HistoryStore(url: folder.file(HistoryStore.fileName), earlierFilesIn: nil).load().contents.playback
        #expect(kept.queue == [.sample(500), .sample(501)] && kept.history == [.sample(502)])
    }

    /// Some of it is there already, from an import that never finished or a session while the file was unreadable: nothing doubles, and
    /// the later record of a video stands.
    @Test func aHalfImportedStoreIsCompleted() throws {
        let state = try writeFiles()
        do {
            let store = HistoryStore(url: folder.file(HistoryStore.fileName), earlierFilesIn: nil)
            for record in state.history.prefix(10) { store.save(.watched(record)) }
            store.save(.queue([.sample(2), .sample(50)]))
            store.save(.watched(WatchRecord(video: .sample(12), seconds: 444, completed: false, updatedAt: Date(timeIntervalSince1970: 1_900_000_000))))
            store.flush()
        }
        let playback = opened().contents.playback
        #expect(Set(playback.history.map(\.id)) == Set(state.history.map(\.id)) && playback.history.count == state.history.count)
        #expect(playback.resumePosition(for: FeedVideo.sample(12).id) == 444)
        #expect(playback.queue == [.sample(2), .sample(50)] + [1, 3, 4, 5, 6, 7].map { .sample($0) })
    }

    // MARK: With a newer or restored store

    @Test func aNewerStoreIsNotReplacedByTheOldFiles() throws {
        try writeFiles()
        do { let database = try Database(url: folder.file(HistoryStore.fileName)); try database.execute("PRAGMA user_version = 2") }
        let (contents, condition) = opened()
        #expect(contents.playback.history.isEmpty && condition.unsaved == folder.file(HistoryStore.fileName))
    }

    @Test func aRestoreInPlaceOfEverythingLeavesTheFilesOut() throws {
        try writeFiles()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: playbackFile.path)
        do {
            let store = store()
            _ = store.load()
            try store.replace(with: .init(playback: PlaybackState(history: [.sample(500)])), merged: false, keepingOldIn: folder.file("kept"))
            store.flush()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: playbackFile.path)
        #expect(opened().contents.playback.history.map(\.id) == [FeedVideo.sample(500).id])
    }

    /// Brought over, then edited; then the store can't be read, or goes missing. A daily copy knows the files were brought over.
    @Test(arguments: [false, true]) func whatWasRemovedStaysRemovedInANewStore(missing: Bool) throws {
        try writeFiles()
        do {
            let store = store()
            _ = store.load()
            store.save(.forgotten(id: FeedVideo.sample(3).id)); store.save(.queue([])); store.flush()
        }
        let file = folder.file(HistoryStore.fileName), copy = DailyBackups.folder(in: folder.url).appending(path: "2026-12-22")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        _ = try HistoryStore.copy(file, to: copy.appending(path: HistoryStore.fileName))
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        if missing {
            #expect(opened().contents.playback.history.isEmpty)
        } else {
            folder.write("damaged", to: HistoryStore.fileName)
            let store = store(), mine = store.load().contents
            let new = try mine.merged(with: HistoryStore.read(copy.appending(path: HistoryStore.fileName)))
            try store.replace(with: new, merged: true, keepingOldIn: folder.file("kept"))
            let again = try #require(store.retry(mine: new), "the earlier files are looked at once more")
            #expect(again.contents.playback.history.count == 29 && again.condition == .init())
            let next = opened().contents.playback
            #expect(next.history.count == 29 && next.record(for: FeedVideo.sample(3).id) == nil && next.queue.isEmpty)
        }
    }

    // MARK: An older version used again

    /// It goes on in playback.json. What was watched there joins; what it still lists from before doesn't, and a newer record stands.
    @Test func whatAnOlderVersionWatchedJoins() throws {
        var old = try writeFiles()
        do {
            let store = store()
            _ = store.load()
            store.save(.forgotten(id: FeedVideo.sample(4).id)); store.save(.queue([]))
            store.save(.watched(WatchRecord(video: .sample(5), seconds: 444, completed: false, updatedAt: .now + 900))); store.flush()
        }
        old.recordWatch(.sample(500), seconds: 70, at: .now + 300); old.recordWatch(.sample(5), seconds: 111, at: .now + 300)
        try JSONEncoder().encode(old).write(to: playbackFile)
        try FileManager.default.setAttributes([.modificationDate: Date.now + 300], ofItemAtPath: playbackFile.path)
        for _ in 0..<2 {
            let (contents, condition) = opened(), playback = contents.playback
            #expect(condition == .init() && playback.history.count == 30)
            #expect(playback.resumePosition(for: FeedVideo.sample(500).id) == 70 && playback.resumePosition(for: FeedVideo.sample(5).id) == 444)
            #expect(playback.record(for: FeedVideo.sample(4).id) == nil && playback.queue.isEmpty)
        }
    }
}
