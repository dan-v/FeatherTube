import Foundation
import Testing
import TubeCore

@Suite struct FragmentIndexTests {
    @Test func fragmentIndexes() {
        func integer(_ value: UInt64, _ count: Int) -> Data {
            Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func box(_ kind: String, _ payload: Data, extended: Bool = false) -> Data {
            if extended { return integer(1, 4) + Data(kind.utf8) + integer(UInt64(payload.count + 16), 8) + payload }
            return integer(UInt64(payload.count + 8), 4) + Data(kind.utf8) + payload
        }
        let ftyp = box("ftyp", Data("dash".utf8) + integer(0, 4)), moov = box("moov", box("mvex", Data()))
        func fixture(version: UInt64 = 0, firstOffset: UInt64 = 9, scale: UInt64 = 1000,
                     reference: UInt64 = 100, ticks: UInt64 = 1500, sap: UInt64 = 0x90000000,
                     movie: Data? = nil, extended: Bool = false) -> Data {
            let count = version == 0 ? 4 : 8
            let fields: [(UInt64, Int)] = [(version << 24, 4), (1, 4), (scale, 4), (250, count),
                                          (firstOffset, count), (0, 2), (2, 2), (reference, 4),
                                          (ticks, 4), (sap, 4), (200, 4), (2000, 4), (0x90000000, 4)]
            var body = Data()
            for (value, bytes) in fields { body.append(integer(value, bytes)) }
            return ftyp + (movie ?? moov) + box("sidx", body, extended: extended)
        }
        func failure(_ data: Data) -> FragmentIndex.Failure? {
            do { _ = try FragmentIndex.parse(data); return nil }
            catch let error as FragmentIndex.Failure { return error }
            catch { Issue.record("Unexpected parser error: \(error)"); return nil }
        }
        let valid = fixture()
        let parsed = try! FragmentIndex.parse(valid)
        #expect(parsed.initializationLength == ftyp.count + moov.count)
        #expect(parsed.segments.count == 2 && parsed.duration == 3.5)
        #expect(parsed.earliestPresentationTime == 0.25 && parsed.peakBitRate == 800)
        #expect(parsed.segments[0].offset == UInt64(valid.count + 9))
        #expect(parsed.segments[1].offset == UInt64(valid.count + 109))
        #expect(parsed.segments.allSatisfy(\.independent) == true)
        let wide = fixture(version: 1, firstOffset: 1 << 33, extended: true)
        #expect(try! FragmentIndex.parse(wide).segments[0].offset == UInt64(wide.count) + (1 << 33))
        let sliced = (Data([0, 0]) + valid).dropFirst(2)
        #expect(try! FragmentIndex.parse(sliced) == parsed)
        for count in 0..<valid.count {
            guard case .incomplete(let required) = failure(Data(valid.prefix(count))) else {
                Issue.record("A truncated prefix must request more bytes: \(count)")
                return
            }
            #expect(required > count && required <= FragmentIndex.maximumPrefixBytes)
        }
        #expect(failure(Data(valid.dropFirst(ftyp.count))) == .unsupported)
        #expect(failure(fixture(scale: 0)) == .malformed)
        #expect(failure(fixture(reference: 0)) == .malformed)
        #expect(failure(fixture(ticks: 0)) == .malformed)
        #expect(failure(fixture(reference: 0x80000064)) == .unsupported)
        #expect(failure(fixture(version: 1, firstOffset: .max)) == .malformed)
        #expect(failure(fixture(movie: box("moov", Data()))) == .unsupported)
        #expect(failure(ftyp + integer(2_000_000, 4) + Data("free".utf8)) == .unsupported)
        #expect(failure(integer(1, 4) + Data("ftyp".utf8) + integer(.max, 8)) == .unsupported)
        var badCount = valid
        badCount.replaceSubrange((ftyp.count + moov.count + 30)..<(ftyp.count + moov.count + 32), with: integer(65535, 2))
        #expect(failure(badCount) == .malformed)

        let url = URL(string: "https://example.invalid/media?signature=test-only")!
        let playlists = try! IndexedPlaylists(variants: [.init(index: parsed, url: url, width: 1920, height: 1080, codec: "avc1.640028")], audioIndex: parsed, audioURL: url, audioCodec: "mp4a.40.2")
        let text = String(decoding: playlists.videos[0], as: UTF8.self)
        #expect(text.contains("#EXT-X-VERSION:8\n") && text.contains("#EXT-X-TARGETDURATION:2\n"))
        #expect(text.contains("#EXT-X-MAP:URI=\"{$media}\",BYTERANGE=\"\(parsed.initializationLength)@0\""))
        #expect(text.contains("#EXT-X-BYTERANGE:100@\(valid.count + 9)\n{$media}\n"))
        #expect(text.components(separatedBy: url.absoluteString).count == 2)
        #expect(text.hasSuffix("#EXT-X-ENDLIST\n"))
        let sdrMaster = String(decoding: playlists.master, as: UTF8.self)
        #expect(!sdrMaster.contains("VIDEO-RANGE") && !sdrMaster.contains("FRAME-RATE"))
        // HDR AV1 (PQ transfer) declares its range and frame rate, which AVFoundation requires to play it.
        let hdr = try! IndexedPlaylists(variants: [.init(index: parsed, url: url, width: 3840, height: 2160, codec: "av01.0.13M.10.0.110.09.16.09.0", frameRate: 60)], audioIndex: parsed, audioURL: url, audioCodec: "mp4a.40.2")
        #expect(String(decoding: hdr.master, as: UTF8.self).contains("AUDIO=\"audio\",VIDEO-RANGE=PQ,FRAME-RATE=60.000\n"))
        #expect(IndexedPlaylists.videoRange(codec: "av01.0.12M.10.0.110.09.18.09.0") == "HLG")
        #expect(IndexedPlaylists.videoRange(codec: "av01.0.13M.08") == nil && IndexedPlaylists.videoRange(codec: "avc1.640028") == nil)
        func rejected(_ index: FragmentIndex, codec: String = "avc1.640028") -> Bool {
            (try? IndexedPlaylists(variants: [.init(index: index, url: url, width: 1920, height: 1080, codec: codec)], audioIndex: parsed, audioURL: url, audioCodec: "mp4a.40.2")) == nil
        }
        #expect(rejected(try! FragmentIndex.parse(fixture(sap: 0))))
        #expect(rejected(try! FragmentIndex.parse(fixture(ticks: 10000))))
        #expect(rejected(parsed, codec: "avc1\"\ninvalid"))
        #expect(rejected(parsed, codec: "avc1\r\ninvalid"))
        #expect(rejected(parsed, codec: "avc1\0invalid"))

        let extreme = try! FragmentIndex.parse(fixture(scale: UInt64(UInt32.max), reference: 0x7FFFFFFF, ticks: 1))
        #expect((try? IndexedPlaylists(variants: [.init(index: extreme, url: url, width: 1920, height: 1080, codec: "avc1.640028")], audioIndex: extreme, audioURL: url, audioCodec: "mp4a.40.2")) == nil)

        // Exercise bounds and arithmetic through mutations of an otherwise structured index.
        var seed: UInt64 = 41
        for _ in 0..<5000 {
            seed = seed &* 6364136223846793005 &+ 1
            var mutated = valid
            let offset = Int(seed % UInt64(mutated.count))
            mutated[offset] ^= UInt8(truncatingIfNeeded: seed >> 32)
            if let index = try? FragmentIndex.parse(mutated) {
                #expect(index.segments.allSatisfy { $0.length > 0 && $0.duration.isFinite && $0.duration > 0 })
            }
        }
    }
}
