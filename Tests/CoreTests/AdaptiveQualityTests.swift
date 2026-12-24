import Foundation
import Testing
import TubeCore

@Suite struct AdaptiveQualityTests {
    @Test func listeningAudio() {
        func formats(_ json: String) -> [AdaptiveVideoFormat] { try! JSONDecoder().decode([AdaptiveVideoFormat].self, from: Data(json.utf8)) }
        let list = formats("""
        [{"url":"https://a.invalid/v","ext":"mp4","vcodec":"avc1.64","acodec":"none","tbr":4000},
         {"url":"https://a.invalid/dub","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","tbr":256,"language":"de","language_preference":-1},
         {"url":"https://a.invalid/orig","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","tbr":128,"language":"en","language_preference":10},
         {"url":"https://a.invalid/webm","ext":"webm","vcodec":"none","acodec":"opus","tbr":160,"language_preference":10},
         {"url":"https://a.invalid/drm","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","tbr":512,"has_drm":true,"language_preference":10},
         {"url":"http://a.invalid/plain","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","tbr":512,"language_preference":10}]
        """)
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: list)?.url?.lastPathComponent == "orig", "the original m4a, over a dub, opus, DRM or plain HTTP")
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: Array(list[0...1]))?.url?.lastPathComponent == "dub", "any m4a when no track is marked original")
        #expect(AdaptiveVideoFormat.bestListeningAudio(in: [list[0]]) == nil)
    }

    @Test func adaptiveQuality() {
        func index(_ durations: [UInt64], sizes: [UInt64]? = nil, start: UInt64 = 0, independent: Bool = true) -> FragmentIndex {
            func integer(_ value: UInt64, _ count: Int) -> Data {
                Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
            }
            func box(_ type: String, _ payload: Data) -> Data {
                integer(UInt64(payload.count + 8), 4) + Data(type.utf8) + payload
            }
            var body = integer(0, 4) + integer(1, 4) + integer(1000, 4) + integer(start, 4) + integer(0, 4)
            body += integer(0, 2) + integer(UInt64(durations.count), 2)
            for (offset, duration) in durations.enumerated() {
                body += integer(sizes?[offset] ?? 100_000, 4) + integer(duration, 4) + integer(independent ? 0x90000000 : 0, 4)
            }
            return try! FragmentIndex.parse(box("ftyp", Data("dash".utf8) + integer(0, 4)) + box("moov", box("mvex", Data())) + box("sidx", body))
        }
        let url = URL(string: "https://example.invalid/video?signature=test-only")!
        let base = index([2000, 2000, 2000], sizes: [900_000, 800_000, 700_000])
        let audio = index([1900, 1900, 2200], sizes: [30_000, 30_000, 35_000])
        func variant(_ idx: FragmentIndex, width: Int = 1920, height: Int = 1080, codec: String = "avc1.640028", fps: Double = 60) -> IndexedPlaylists.Variant {
            .init(index: idx, url: url, width: width, height: height, codec: codec, frameRate: fps)
        }
        let listening = try! IndexedPlaylists.audioOnly(index: audio, url: url, codec: "mp4a.40.2")
        let listeningMaster = String(decoding: listening["master.m3u8"]!, as: UTF8.self)
        #expect(listeningMaster.contains("CODECS=\"mp4a.40.2\"") && !listeningMaster.contains("RESOLUTION") && listeningMaster.contains("audio.m3u8"))
        #expect(String(decoding: listening["audio.m3u8"]!, as: UTF8.self).contains("#EXT-X-ENDLIST"))
        #expect((try? IndexedPlaylists.audioOnly(index: audio, url: url, codec: "bad\"codec")) == nil)
        let primary = variant(base)
        let lower = variant(index([2000, 2000, 2000]), width: 640, height: 360, fps: 30)
        checkAdaptiveManifest(lower: lower.index, misaligned: index([1900, 2100, 2000]), audio: audio, url: url)
        let playlists = try! IndexedPlaylists(variants: [primary, lower], audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")
        let master = String(decoding: playlists.master, as: UTF8.self)
        #expect(master.components(separatedBy: "#EXT-X-STREAM-INF:").count == 3)
        #expect(master.contains("BANDWIDTH=3326667,AVERAGE-BANDWIDTH=3326667,RESOLUTION=1920x1080"))
        // A burst counts for what it takes out of the buffer: one 5 s segment of 8 Mbit against a 6 s buffer, not its own 1.6 Mbit/s.
        var bursty = [UInt64](repeating: 100_000, count: 20); bursty[10] = 1_000_000
        let burst = index([UInt64](repeating: 5000, count: 20), sizes: bursty)
        #expect(burst.peakBitRate == 1_600_000 && abs(burst.sustainedBitRate(buffer: 6) - 8_000_000 / 11.0) < 1)
        #expect(base.sustainedBitRate(buffer: 6) == 19_200_000 / 6.0, "never below the average")
        #expect(master.contains("FRAME-RATE=60.000\nvideo.m3u8") && master.contains("FRAME-RATE=30.000\nvideo-1.m3u8"))
        #expect(master.range(of: "\nvideo-1.m3u8")!.lowerBound < master.range(of: "\nvideo.m3u8")!.lowerBound)
        #expect(playlists.resources.count == 4 && playlists.resources["video-1.m3u8"] != nil)
        for data in playlists.videos + [playlists.audio] {
            #expect(String(decoding: data, as: UTF8.self).contains("#EXT-X-TARGETDURATION:3\n"))
        }
        func rejects(_ other: IndexedPlaylists.Variant) -> Bool {
            (try? IndexedPlaylists(variants: [primary, other], audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")) == nil
        }
        // Equal total duration does not imply safe switching; every boundary must align.
        #expect(rejects(variant(index([1900, 2100, 2000]))))
        #expect(rejects(variant(index([2000, 2000, 2000], start: 100))))
        #expect(rejects(variant(index([3000, 3000]))))
        #expect(rejects(variant(index([2000, 2000, 2000], independent: false))))
        #expect(rejects(variant(base, codec: "av01.0.08M.08")))
        #expect(rejects(variant(base, width: 1440)))
        #expect(rejects(variant(base, width: 3840, height: 2160)))
        #expect(rejects(variant(base, fps: 24)))
        #expect(rejects(variant(base, fps: .nan)))
        let pq = variant(base, codec: "av01.0.13M.10.0.110.09.16.09.0")
        let sdr = variant(base, codec: "av01.0.08M.08")
        #expect((try? IndexedPlaylists(variants: [pq, sdr], audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")) == nil)
        #expect((try? IndexedPlaylists(variants: [], audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")) == nil)

        func format(_ extra: [String: Any] = [:]) -> [String: Any] {
            var fields: [String: Any] = ["url": url.absoluteString, "width": 1280, "height": 720, "fps": 30,
                                        "vcodec": "avc1.64001f", "acodec": "none", "ext": "mp4", "protocol": "https", "tbr": 1000]
            fields.merge(extra) { _, new in new }; return fields
        }
        let inputs = [format(), format(["fps": 60, "tbr": 2000]), format(["fps": 60, "tbr": 2100]),
                      format(["width": 640, "height": 360]), format(["width": 256, "height": 144]),
                      format(["width": 1920, "height": 1080]), format(["width": 3840, "height": 2160]),
                      format(["vcodec": "av01.0.08M.08"]), format(["has_drm": true]), format(["acodec": "mp4a.40.2"]),
                      format(["protocol": "m3u8_native"]), format(["url": "http://example.invalid/insecure"]),
                      format(["fps": 25]), format(["width": 720]), format(["ext": "webm"]), ["format_note": "storyboard"]]
        let formats = try! JSONDecoder().decode([AdaptiveVideoFormat].self, from: JSONSerialization.data(withJSONObject: inputs))
        let ladder = AdaptiveVideoFormat.ladder(from: formats, width: 1920, height: 1080, codec: "avc1.640028", frameRate: 60, lowPower: false)
        #expect(ladder.map(\.height) == [720, 360, 144])
        #expect(ladder.first?.fps == 60 && ladder.first?.tbr == 2100)
        let battery = AdaptiveVideoFormat.ladder(from: formats, width: 1920, height: 1080, codec: "avc1.640028", frameRate: 30, lowPower: true)
        #expect(battery.first?.fps == 30 && battery.count == 3)
        #expect(AdaptiveVideoFormat.ladder(from: formats, width: 1920, height: 1080, codec: "vp09", frameRate: 30, lowPower: false).isEmpty)
        #expect(AdaptiveVideoFormat.ladder(from: formats, width: 3840, height: 2160, codec: pq.codec, frameRate: 60, lowPower: false).isEmpty)
    }

    private func checkAdaptiveManifest(lower: FragmentIndex, misaligned: FragmentIndex, audio: FragmentIndex, url: URL) {
        func rung(_ height: Int, _ bits: Double, fps: Double = 30) -> AdaptiveManifest.Rung {
            .init(url: URL(string: "https://media.example/\(height).mp4")!, width: height * 16 / 9, height: height, codec: "avc1.640028", frameRate: fps, averageBitRate: bits)
        }
        let average = lower.segments.reduce(0.0) { $0 + Double($1.length) * 8 } / lower.duration
        let rungs = [rung(1080, 8_000_000, fps: 60), rung(720, 3_000_000), rung(360, average)]
        #expect(AdaptiveManifest.startingRung(rungs, audioBitRate: 130_000) == 2, "The sharpest within 2 Mbit/s")
        #expect(AdaptiveManifest.startingRung([rung(1080, 8_000_000), rung(720, 3_000_000)], audioBitRate: 130_000) == 1, "Else the smallest")
        #expect(AdaptiveManifest.startingRung([rung(2160, 9_000_000), rung(1080, 3_000_000), rung(360, 500_000)], audioBitRate: 130_000, throughput: 25_000_000) == 1, "Sharper on a line known to carry it")
        #expect(AdaptiveManifest.startingRung([rung(1080, 3_000_000), rung(720, 1_500_000), rung(360, 500_000)], audioBitRate: 130_000, throughput: 1_200_000) == 2, "Smaller on a slow one")
        #expect(AdaptiveManifest.startingRung([rung(1080, 3_000_000), rung(720, 1_500_000)], audioBitRate: 130_000, throughput: 5_000_000) == 1, "In between, as with nothing known")
        let manifest = try! AdaptiveManifest(rungs: rungs, start: 2, startIndex: lower, audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")
        let master = String(decoding: manifest.master, as: UTF8.self)
        let order = ["video-2.m3u8", "video-1.m3u8", "video.m3u8"].map { master.range(of: "\n" + $0)!.lowerBound }
        #expect(order == order.sorted(), "The player starts on the first listed: the start, then upward")
        #expect(master.contains("RESOLUTION=1920x1080") && master.contains("FRAME-RATE=60.000\nvideo.m3u8") && master.contains("AVERAGE-BANDWIDTH="))
        // Same burst as the rung that was read: a rung twice its bitrate is declared twice its video share.
        let doubled = try! AdaptiveManifest(rungs: [rung(720, average * 2), rung(360, average)], start: 1, startIndex: lower, audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")
        let declared = String(decoding: doubled.master, as: UTF8.self).components(separatedBy: "BANDWIDTH=").filter { $0.contains(",AVERAGE-") }.compactMap { Double($0.prefix { $0.isNumber }) }
        let sound = audio.sustainedBitRate(buffer: IndexedPlaylists.forwardBuffer), first = lower.sustainedBitRate(buffer: IndexedPlaylists.forwardBuffer)
        #expect(declared.count == 2 && abs(declared[0] - ceil(first + sound)) < 2 && abs(declared[1] - (first * 2 + sound)) < 2)
        // A rung that reads and lines up gets its playlist, above or below the start.
        let above = try! manifest.playlist(rung: 1, index: lower)
        #expect(String(decoding: above, as: UTF8.self).contains("media.example/720.mp4"))
        #expect(!String(decoding: above, as: UTF8.self).contains("360.mp4"))
        // One that doesn't line up is refused, and only that rung.
        #expect((try? manifest.playlist(rung: 1, index: misaligned)) == nil)
        #expect((try? manifest.playlist(rung: 9, index: lower)) == nil)
        #expect((try? AdaptiveManifest(rungs: [rung(360, .nan)], start: 0, startIndex: lower, audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")) == nil)
        #expect((try? AdaptiveManifest(rungs: rungs, start: 5, startIndex: lower, audioIndex: audio, audioURL: url, audioCodec: "mp4a.40.2")) == nil)
    }
}
