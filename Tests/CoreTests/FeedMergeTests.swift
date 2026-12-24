import Foundation
import Testing
@testable import TubeCore

/// Listings give ages ("2 hours ago"), read at different times of a video that came out on day 0 at 10:00.
@Suite struct UploadDateTests {
    static let hour = 3_600.0, day = 86_400.0
    let published = 10 * hour
    /// The video as a listing read at `now` gives it: its age in whole units.
    func listed(at now: Double, unit: Double, live: Bool? = nil) -> FeedVideo {
        .sample(1, timestamp: now - ((now - published) / unit).rounded(.down) * unit, resolution: unit, live: live)
    }
    func merge(_ fresh: FeedVideo, into earlier: FeedVideo, at now: Double) -> FeedVideo? {
        FeedMerge.merge([fresh], into: [earlier], followed: [fresh.channelID], now: Date(timeIntervalSince1970: now)).first
    }

    @Test func aCoarserListingDoesNotMoveADateItAgreesWith() {
        let first = listed(at: published + 2.5 * Self.hour, unit: Self.hour), later = published + 47 * Self.hour
        let merged = merge(listed(at: later, unit: Self.day), into: first, at: later)
        #expect(merged?.timestamp == first.timestamp)
        #expect(merged?.timestampResolution == Self.hour)
    }

    @Test func theSameAgeReadLaterDoesNotMoveIt() {
        let first = listed(at: published + 25 * Self.hour, unit: Self.day), later = published + 47 * Self.hour
        #expect(merge(listed(at: later, unit: Self.day), into: first, at: later)?.timestamp == first.timestamp)
    }

    @Test func aFinerListingReplacesACoarserOne() {
        let first = listed(at: published + 25 * Self.hour, unit: Self.day), fresh = listed(at: published + 26 * Self.hour, unit: Self.hour)
        #expect(merge(fresh, into: first, at: published + 26 * Self.hour)?.timestamp == fresh.timestamp)
    }

    @Test func aListingThatContradictsTheDateReplacesIt() {
        let first = FeedVideo.sample(1, timestamp: published - 9 * Self.day, resolution: Self.hour), later = published + 25 * Self.hour
        let fresh = listed(at: later, unit: Self.day)
        #expect(merge(fresh, into: first, at: later)?.timestamp == fresh.timestamp)
    }

    @Test func aStreamsListingTimeIsNotItsDate() {
        let live = FeedVideo.sample(1, timestamp: published + 30 * Self.hour, live: true), later = published + 49 * Self.hour
        let recording = listed(at: later, unit: Self.day)
        #expect(merge(recording, into: live, at: later)?.timestamp == recording.timestamp)
    }

    /// The whole fault, as it was seen: refreshed every few hours for three days, a video stays in the day it came out.
    @Test func threeDaysOfRefreshesKeepItsDay() throws {
        var video = listed(at: published + 1.2 * Self.hour, unit: Self.hour)
        for hours in stride(from: 5.0, to: 72, by: 5) {
            let now = published + hours * Self.hour
            video = try #require(merge(listed(at: now, unit: hours < 24 ? Self.hour : Self.day), into: video, at: now))
            #expect(abs(try #require(video.timestamp) - published) <= Self.hour, "after \(hours) hours")
        }
    }
}
