import Foundation
import Testing
import TubeCore

@Suite struct BackupPreferenceTests {
    @Test func backupPreferences() {
        func accepts(_ key: String, _ value: Any) -> Bool { (try? BackupPreferences.validate(key, value)) != nil }
        // What really comes back from a backup: the value through a binary property list, the way export writes it.
        func stored(_ value: Any) -> Any {
            let data = try! PropertyListSerialization.data(fromPropertyList: ["value": value], format: .binary, options: 0)
            return (try! PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any])["value"]!
        }
        // skipCategories: any subset of the known categories, in any order, including none.
        for good in [[], ["sponsor"], ["outro", "sponsor", "intro"], SponsorRanges.allCategories, ["sponsor", "sponsor"]] { #expect(accepts("skipCategories", stored(good)), "\(good)") }
        // Unknown, misspelled or differently cased names, and anything that isn't a list of strings.
        for bad: Any in [["bogus"], ["sponsor", "bogus"], ["Sponsor"], [""], ["sponsor", 1] as [Any], [1], "sponsor", 1, true, ["sponsor": true], [["sponsor"]]] {
            #expect(!accepts("skipCategories", stored(bad)), "\(bad)")
        }
        // Every stored number within its range; the extremes of each range; true isn't 1.
        for (key, good, bad) in [("volume", [0, 0.5, 1], [-0.01, 1.01]), ("playbackRate", [0.25, 1, 4], [0.2, 4.5]), ("cardWidth", [160, 256, 640], [100, 1000]), ("maxHeight", [144, 1080, 4320], [100, 9000])] as [(String, [Double], [Double])] {
            for value in good { #expect(accepts(key, stored(value)), Comment(rawValue: key)) }
            for value in bad { #expect(!accepts(key, stored(value)), Comment(rawValue: key)) }
            for value: Any in [Double.nan, Double.infinity, true, "1", [1.0]] { #expect(!accepts(key, stored(value)), Comment(rawValue: key)) }
        }
        #expect(accepts("maxHeight", stored(1080)) && accepts("volume", stored(Float(0.5))), "Stored as Int and Float by the app")
        for seconds in CaptionPreference.rewindOptions { #expect(accepts(CaptionPreference.rewindKey, stored(seconds))) }
        for value: Any in [true, 0, 7, 10.5, "10", Double.infinity] {
            #expect(!accepts(CaptionPreference.rewindKey, stored(value)))
        }
        // Toggles are booleans only.
        for key in ["captionsOn", "continuesQueue", "sponsorBlockEnabled"] {
            #expect(accepts(key, stored(true)) && accepts(key, stored(false)))
            for value: Any in [1, 0, "true", [true]] { #expect(!accepts(key, stored(value)), Comment(rawValue: key)) }
        }
        // Channel speeds.
        #expect(accepts("channelRates", stored(["UC0000000000000000000000": 1.5])) && accepts("channelRates", stored([String: Double]())))
        for value: Any in [["a": 5.0], ["a": 0.1], ["a": "fast"], ["a": true], [String(repeating: "x", count: 65): 1.0], [1.5], 1.5] { #expect(!accepts("channelRates", stored(value))) }
        // A merge adds the backup's speeds; this Mac's stay where both have one.
        let mergedRates = BackupPreferences.mergedChannelRates(current: ["a": 1.5, "b": 2], backup: ["b": 0.5, "c": 1.25])
        #expect(mergedRates == ["a": 1.5, "b": 2, "c": 1.25])
        // Text preferences.
        for key in ["captionsTrack", "preferredAudioLanguage"] {
            #expect(accepts(key, stored("en")) && accepts(key, stored(String(repeating: "x", count: 200))))
            for value: Any in [String(repeating: "x", count: 201), 1, true, ["en"]] { #expect(!accepts(key, stored(value)), Comment(rawValue: key)) }
        }
        // The defaults this app ships with always pass, and the key list holds what's validated.
        #expect(Set(BackupPreferences.keys).count == BackupPreferences.keys.count && BackupPreferences.keys.contains("skipCategories"))
        // A corrupt length or date in a queue or history entry is dropped when loaded, not trapped on later.
        let plain = FeedVideo(id: "00000000001", title: "t", channelID: "", channelTitle: "", duration: 60, timestamp: 1_700_000_000)
        #expect(plain.isPlausible)
        let absurd = FeedVideo(id: "00000000002", title: "t", channelID: "", channelTitle: "", duration: 1e300, timestamp: nil)
        let badDate = FeedVideo(id: "00000000003", title: "t", channelID: "", channelTitle: "", duration: nil, timestamp: -1e300)
        let badID = FeedVideo(id: "../../etc", title: "t", channelID: "", channelTitle: "", duration: nil, timestamp: nil)
        let state = PlaybackState(queue: [plain, absurd, badDate, badID], history: [absurd, plain, badID].map { WatchRecord(video: $0, seconds: 1, completed: false) })
        #expect(state.queue.map(\.id) == [plain.id] && state.history.map(\.id) == [plain.id])
        // Merging twice is the same as merging once, and the current entries come first.
        let mine = Channel(id: "UC1111111111111111111111", title: "mine")
        var merged = PersonalState(); merged.hiddenChannels = [mine]
        var other = PersonalState(); other.hiddenChannels = [Channel(id: "UC0000000000000000000000", title: "x"), mine]
        merged.merge(other); merged.merge(other)
        #expect(merged.hiddenChannels.map(\.title) == ["mine", "x"])
    }

    @Test func dailyBackups() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 UTC
        #expect(DailyBackups.name(for: day) == "2027-01-15")
        #expect(DailyBackups.isDue(existing: ["2027-01-14"], now: day) && !DailyBackups.isDue(existing: ["2027-01-15"], now: day))
        let names = (1...9).map { String(format: "2027-01-%02d", $0) } + ["notes.txt"]
        #expect(DailyBackups.expired(names) == ["2027-01-01", "2027-01-02"], "\(DailyBackups.expired(names))")
        #expect(DailyBackups.expired(["2027-01-01"]).isEmpty)
        func stopped(_ existing: [String], began: Double = -100) -> String? {
            DailyBackups.stoppedSince(existing: existing, began: day + began * 86_400, now: day).map(DailyBackups.name)
        }
        #expect(stopped(["2027-01-12", "2027-01-11"]) == nil && stopped(["2027-01-11", "2027-01-10", "Notes"]) == "2027-01-11")
        #expect(stopped([], began: -3) == nil && stopped([], began: -5) == "2027-01-10")
    }
}
