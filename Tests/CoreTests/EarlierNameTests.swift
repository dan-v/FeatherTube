import Foundation
import Testing
@testable import TubeCore

@Suite struct EarlierNameTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("earlier-name-\(UUID().uuidString)")
    var earlier: URL { root.appendingPathComponent("YouTube Lite") }
    var new: URL { root.appendingPathComponent("FeatherTube") }

    func text(_ name: String, in folder: URL) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
    func write(_ text: String, _ name: String, in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    @Test func everythingIsCopiedOnceAndTheEarlierFolderStays() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("watched", "history.sqlite", in: earlier)
        try write("a day", "2026-12-20.json", in: earlier.appendingPathComponent("Backups"))
        try write("half", "history.sqlite", in: root.appendingPathComponent("FeatherTube.arriving"))   // cut short last time
        try EarlierName.bringFolder(from: earlier, to: new)
        #expect(text("history.sqlite", in: new) == "watched" && text("2026-12-20.json", in: new.appendingPathComponent("Backups")) == "a day")
        #expect(text("history.sqlite", in: earlier) == "watched")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("FeatherTube.arriving").path))
        try write("watched more", "history.sqlite", in: new)
        try EarlierName.bringFolder(from: earlier, to: new)
        #expect(text("history.sqlite", in: new) == "watched more", "never over what's here")
    }

    @Test func aNewPersonStartsWithNothing() throws {
        try EarlierName.bringFolder(from: earlier, to: new)
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }

    @Test func aRunningEarlierAppIsNeverCopiedFrom() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try write("1\n", ".in-use", in: earlier)
        let held = open(earlier.appendingPathComponent(".in-use").path, O_RDWR)
        #expect(flock(held, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: EarlierName.Failure.inUse) { try EarlierName.bringFolder(from: earlier, to: new) }
        #expect(!FileManager.default.fileExists(atPath: new.path))
        close(held)
        try EarlierName.bringFolder(from: earlier, to: new)
        #expect(FileManager.default.fileExists(atPath: new.path) && text(".in-use", in: new) == nil)
    }

    @Test func aCopyThatFailsSaysSoAndLeavesNoEmptyFolder() throws {
        defer { chmod(root.path, 0o700); try? FileManager.default.removeItem(at: root) }
        try write("watched", "history.sqlite", in: earlier)
        chmod(root.path, 0o500)
        #expect(throws: EarlierName.Failure.self) { try EarlierName.bringFolder(from: earlier, to: new) }
        #expect(!FileManager.default.fileExists(atPath: new.path))
    }

    @Test func settingsComeOverOnceAndLaterChangesStay() throws {
        let suite = "earlier-name-\(UUID().uuidString)", preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        EarlierName.bringPreferences(["volume": 0.4, "maxHeight": 1440], to: preferences)
        #expect(preferences.double(forKey: "volume") == 0.4 && preferences.integer(forKey: "maxHeight") == 1440)
        preferences.removeObject(forKey: "maxHeight"); preferences.set(0.9, forKey: "volume")
        EarlierName.bringPreferences(["volume": 0.4, "maxHeight": 1440], to: preferences)
        #expect(preferences.double(forKey: "volume") == 0.9 && preferences.object(forKey: "maxHeight") == nil)
    }

    @Test func linksOfBothNamesOpen() {
        for scheme in ["feathertube", "youtubelite"] {
            #expect(Route(deepLink: URL(string: "\(scheme)://watch?v=dQw4w9WgXcQ&t=42")!) == .watch("dQw4w9WgXcQ", time: 42))
        }
    }
}
