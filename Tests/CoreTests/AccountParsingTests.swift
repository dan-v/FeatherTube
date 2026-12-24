import Foundation
import Testing
import TubeCore

@Suite struct AccountParsingTests {
    @Test func accountParsing() {
        let text = #"<script>ytcfg.set({"one":{"text":"escaped \" and } brace","array":[{"a":1}]}});ytcfg.set({"two":2});</script>"#
        let objects = PageJSON.objects(in: text, after: "ytcfg.set(")
        #expect(objects.count == 2)
        #expect(objects[1]["two"] as? Int == 2)
        let rows = "# Netscape HTTP Cookie File\n.youtube.com\tTRUE\t/\tTRUE\t0\tSAPISID\tfake-session\n.evil.com\tTRUE\t/\tTRUE\t0\tother\tprivate\n.youtube.com\tTRUE\t/\tTRUE\t1\texpired\tfake\n#HttpOnly_.youtube.com\tTRUE\t/\tTRUE\t0\tSID\tfake-http-only\n"
        let cookies = YouTubeCookie.parse(Data(rows.utf8), now: 100)
        #expect(cookies.map(\.name) == ["SAPISID", "SID"])
    }
}
