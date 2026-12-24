import Foundation
import Testing
import TubeCore

@Suite struct PlaybackSpeedsTests {
    @Test func aChannelsOwnSpeedAndTheUsualOne() {
        let name = "speeds-" + UUID().uuidString, defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var speeds = PlaybackSpeeds(defaults)
        #expect(speeds.usual == 1 && speeds.speed(for: "UC1") == 1 && speeds.speed(for: nil) == 1 && !speeds.remembers("UC1"))
        speeds.chose(1.5, for: "UC1")
        #expect(speeds.usual == 1.5 && speeds.channels.isEmpty)
        speeds.remember(2, for: "UC1")
        speeds.chose(1.75, for: "UC1")
        #expect(speeds.speed(for: "UC1") == 1.75 && speeds.speed(for: "UC2") == 1.5 && speeds.usual == 1.5)
        #expect(PlaybackSpeeds(defaults).channels == ["UC1": 1.75], "saved")
        speeds.remember(nil, for: "UC1")
        #expect(speeds.speed(for: "UC1") == 1.5 && PlaybackSpeeds(defaults).channels.isEmpty)
        defaults.set(["UC1": 9.0, "UC2": 0.5], forKey: "channelRates"); defaults.set(7.0, forKey: "playbackRate")
        #expect(PlaybackSpeeds(defaults).channels == ["UC2": 0.5] && PlaybackSpeeds(defaults).usual == 1, "only speeds the menu has")
    }

    @Test func steps() {
        #expect(PlaybackSpeeds.step(from: 1, 1) == 1.25 && PlaybackSpeeds.step(from: 1, -1) == 0.75)
        #expect(PlaybackSpeeds.step(from: 4, 1) == 4 && PlaybackSpeeds.step(from: 0.25, -1) == 0.25 && PlaybackSpeeds.step(from: 1.1, 1) == 1.25)
    }
}
