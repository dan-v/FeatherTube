import Foundation
import ImageIO
import Testing
import TubeCore
import UniformTypeIdentifiers
@testable import TestSupport
@testable import FeatherTube

@MainActor @Suite struct NavigationTests {
    let feeds = FakeFeeds(), account = FakeAccount()

    func app() -> AppModel { .quiet(feeds: feeds, account: account) }

    /// A channel's picture and handle can arrive while you're on its page, and its name link carries them.
    @Test func theSameChannelWithMoreKnownAboutItIsNotAStep() async {
        let app = app()
        app.navigator.browseChannel(.sample(3))
        #expect(app.navigator.history.back.count == 1)
        let filled = Channel(id: Channel.sample(3).id, title: "Channel 3", avatarURL: URL(string: "https://example.com/picture.jpg"))
        await until({ feeds.channel.isWaiting })
        feeds.channel.give(ChannelFeed(channel: filled, videos: [.sample(1)]))
        await until({ app.library.selectedChannel?.avatarURL != nil })
        app.navigator.browseChannel(filled)
        #expect(app.navigator.history.back.count == 1)
        #expect(app.navigator.history.current.channel?.avatarURL != nil, "where you are knows it, for coming back")
        app.navigator.goBack()
        #expect(app.library.selection == .latest && !app.navigator.canGoBack)
    }
}

@Suite struct PictureTests {
    func jpeg(_ width: Int, _ height: Int) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// Half the cards' pictures are exactly the size asked for, and went to the slower software decoder.
    @Test(.enabled(if: HardwareJPEG.available)) func aPictureAlreadyTheRightSizeIsDecodedInHardware() throws {
        let exact = try #require(HardwareJPEG.thumbnail(jpeg(720, 404), maxPixels: 720))
        #expect(exact.width == 720 && exact.height == 404)
        #expect(try HardwareJPEG.thumbnail(jpeg(1280, 720), maxPixels: 720)?.width == 720)
        #expect(try HardwareJPEG.thumbnail(jpeg(320, 180), maxPixels: 720) == nil, "smaller ones aren't blown up")
    }
}
