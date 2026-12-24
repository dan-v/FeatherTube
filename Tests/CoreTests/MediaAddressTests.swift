import Foundation
import Testing
import TubeCore

@Suite struct MediaAddressTests {
    func address(host: String = "rr3---sn-one.googlevideo.com", _ query: String) -> URL { URL(string: "https://\(host)/videoplayback?\(query)")! }

    @Test func theOtherServerIsTheOneTheAddressNames() {
        let other = MediaAddress.alternate(address("mn=sn-one%2Csn-two-9k&fvip=5&sig=a%2Bb%3D"))
        #expect(other?.absoluteString == "https://rr5---sn-two-9k.googlevideo.com/videoplayback?mn=sn-one%2Csn-two-9k&fvip=5&sig=a%2Bb%3D")
        #expect(other.flatMap(MediaAddress.alternate)?.host() == "rr5---sn-one.googlevideo.com", "and back")
    }

    @Test(arguments: ["mn=sn-one&fvip=5", "mn=sn-one,sn-two", "fvip=5", "mn=sn-one,evil.example&fvip=5", "mn=sn-one,sn-a.b/c&fvip=5", "mn=sn-one,sn-two&fvip=x"])
    func anAddressThatNamesNoOtherHasNone(query: String) { #expect(MediaAddress.alternate(address(query)) == nil) }

    @Test func onlyYouTubesMediaServersHaveAnother() {
        #expect(MediaAddress.alternate(address(host: "rr3---sn-one.example.com", "mn=sn-one,sn-two&fvip=5")) == nil)
        #expect(MediaAddress.alternate(address(host: "redirector.googlevideo.com", "mn=sn-one,sn-two&fvip=5")) == nil)
    }

    @Test func aFileKeepsItsNameWhenSignedAgain() {
        let file = "itag=399&lmt=1766024252524906&clen=99903265&dur=740.4"
        #expect(MediaAddress.file(address(file + "&expire=1&sig=A")) == MediaAddress.file(address(host: "rr1---sn-two.googlevideo.com", file + "&expire=2&sig=B")))
        #expect(MediaAddress.file(address(file)) != MediaAddress.file(address(file.replacingOccurrences(of: "399", with: "398"))))
        #expect(MediaAddress.file(address("itag=399&sig=A")) != MediaAddress.file(address("itag=399&sig=B")), "without its size and date an address is only itself")
    }
}
