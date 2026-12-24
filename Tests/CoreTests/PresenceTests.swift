import Testing
import TubeCore

@Suite struct PresenceTests {
    /// Leaving the watch page (`PlaybackPresence`): what pauses, and what a retry while away does.
    @Test func playbackPresence() {
        // Leaving pauses only with the picture nowhere else, not sound alone, and the setting off; the setting is asked last.
        for bits in 0..<32 {
            func bit(_ n: Int) -> Bool { bits & (1 << n) != 0 }
            var asked = false
            let pauses = PlaybackPresence.leavingPauses(showing: bit(0), floating: bit(1), fullScreen: bit(2), listening: bit(3),
                                                        continuesWhenLeaving: { asked = true; return bit(4) }())
            #expect(pauses == (bits == 0), "Leaving with \(bits)")
            #expect(asked == (bits & 0b1111 == 0), "The setting is read only when it decides")
        }
    }

    /// The watch page's suggestions (`RelatedState`): finding, then found (less the videos already known gone) or failed; a released
    /// item's list goes, and what the panel said about it stays until the next video asks.
    @Test func relatedState() {
        func lockup(_ id: String) -> [String: Any] {
            ["lockupViewModel": [
                "contentId": id, "contentType": "LOCKUP_CONTENT_TYPE_VIDEO",
                "contentImage": ["thumbnailViewModel": ["overlays": [["thumbnailBottomOverlayViewModel": ["badges": [["thumbnailBadgeViewModel": ["text": "4:20"]]]]]],
                                                        "image": ["sources": [["url": "https://i.ytimg.com/vi/\(id)/hqdefault.jpg", "width": 336, "height": 188]]]]],
                "rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["commandMetadata": ["webCommandMetadata": ["url": "/watch?v=" + id]]]]]],
                "metadata": ["lockupMetadataViewModel": [
                    "title": ["content": "Video \(id)"],
                    "image": ["decoratedAvatarViewModel": ["rendererContext": ["commandContext": ["onTap": ["innertubeCommand": ["browseEndpoint": ["browseId": "UCYO_jab_esuFRV4b17AJtAw"]]]]]]],
                    "metadata": ["contentMetadataViewModel": ["metadataRows": [["metadataParts": [["text": ["content": "Channel"]]]],
                                                                                ["metadataParts": [["text": ["content": "1M"]], ["text": ["content": "1y ago"]]]]]]]
                ]]
            ]]
        }
        let response: [String: Any] = ["contents": ["twoColumnWatchNextResults": ["secondaryResults": ["secondaryResults": ["results": [
            lockup("IHZwWFHWa-w"), lockup("aircAruvnKk")]]]]]]
        let videos = RelatedVideos.parse(response, excluding: "00000000001")
        #expect(videos.map(\.video.id) == ["IHZwWFHWa-w", "aircAruvnKk"], "Fixture suggestions: \(videos.map(\.video.id))")

        let finding = RelatedState.finding
        #expect(!finding.loaded && finding.videos.isEmpty)
        let found = RelatedState.answer(videos, gone: [])
        #expect(found == .found(videos) && found.loaded && found.videos.count == 2)
        #expect(RelatedState.answer(videos, gone: ["aircAruvnKk"]).videos.map(\.video.id) == ["IHZwWFHWa-w"], "A video known gone isn't suggested")
        #expect(RelatedState.answer([], gone: []) == .found([]) && RelatedState.answer([], gone: []).loaded, "None found is an answer")
        let failed = RelatedState.answer(nil, gone: [])
        #expect(failed == .failed && failed.loaded && failed.videos.isEmpty)
        #expect(found.released == .found([]) && found.released.loaded, "Released: the list goes, \"loaded\" stays")
        #expect(failed.released == .failed && finding.released == .finding)
    }
}
