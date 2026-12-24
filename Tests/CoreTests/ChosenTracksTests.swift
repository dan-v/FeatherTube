import Testing
@testable import TubeCore

@Suite struct ChosenTracksTests {
    func video(_ id: String, height: Int = 1080, note: String? = nil) -> ChosenTracks.Track {
        .init(formatID: id, vcodec: "av01.0.08M.08", width: height * 16 / 9, height: height, tbr: 1_000, formatNote: note)
    }
    func audio(_ id: String, tbr: Double) -> ChosenTracks.Track { .init(formatID: id, vcodec: "none", tbr: tbr) }

    @Test func saysWhichTracksAreTheAccountsPremium() {
        #expect(ChosenTracks(video: video("721", note: "1080p Premium"), audio: audio("141", tbr: 256)).premiumSummary == "1080p Premium video, 256 kbps audio")
        #expect(ChosenTracks(video: video("399"), audio: audio("141-1", tbr: 256)).premiumSummary == "256 kbps audio")
        #expect(ChosenTracks(video: video("399"), audio: audio("140", tbr: 129)).premiumSummary == nil)
    }

    @Test func surroundSoundIsNotPremiumOnly() {
        #expect(ChosenTracks(video: video("721", note: "1080p Premium"), audio: audio("258", tbr: 384)).premiumSummary == "1080p Premium video")
    }

    @Test func aWidePictureCountsByItsShorterSide() {
        #expect(ChosenTracks.Track(formatID: "399", vcodec: "av01", width: 1920, height: 800).resolution == 800)
    }
}
