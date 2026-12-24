import Foundation
import Testing
import TubeCore

@Suite struct StreamExpiryTests {
    @Test func streamExpiry() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func url(_ expire: Int?) -> URL { URL(string: "https://r1.googlevideo.com/videoplayback?id=x" + (expire.map { "&expire=\($0)" } ?? ""))! }
        #expect(StreamExpiry.reuseUntil([url(1_003_000), url(1_002_000)], now: now) == Date(timeIntervalSince1970: 1_001_400),
                     "The earliest expiry, less ten minutes")
        #expect(StreamExpiry.reuseUntil([url(1_100_000)], now: now) == now.addingTimeInterval(3600), "Capped at an hour")
        #expect(StreamExpiry.reuseUntil([url(nil)], now: now) == now.addingTimeInterval(180), "Unsigned URLs keep the old three minutes")
        #expect(StreamExpiry.reuseUntil([url(1_000_300)], now: now) < now, "Nearly expired streams are not reused")
        #expect(StreamExpiry.expired([url(1_003_000), url(1_000_010)], now: now) && !StreamExpiry.expired([url(1_000_060)], now: now))
        #expect(!StreamExpiry.expired([url(nil)], now: now) && !StreamExpiry.expired([], now: now))
    }
}
