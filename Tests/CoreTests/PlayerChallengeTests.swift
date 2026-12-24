import Foundation
import Testing
import TubeCore

@Suite struct PlayerChallengeTests {
    /// Cut from the two files YouTube served for player e03ac44d on 2026-12-23.
    @Test func aPlayerFilesWholeTimestampIsRead() {
        let main = "vis:Math.trunc(c.VIS),signatureTimestamp:20802,autonavState:hka(a.player.V())};x.encryptedHostFlags=a.play"
        let tcl = "vis:Math.trunc(c.VIS),signatureTimestamp:20802001,autonavState:wva(a.player.V())};w.encryptedHostFlags=a.play"
        #expect(PlayerChallenge.signatureTimestamp(inPlayer: main) == 20802)
        #expect(PlayerChallenge.signatureTimestamp(inPlayer: tcl) == 20802001)
        #expect(PlayerChallenge.signatureTimestamp(inPlayer: "{sts: 20802001}") == 20802001)
        #expect(PlayerChallenge.signatureTimestamp(inPlayer: "signatureTimestamp:208020011234") == nil, "a number of another kind")
        #expect(PlayerChallenge.signatureTimestamp(inPlayer: "x") == nil)
    }

    @Test func eachPlayerFileHasItsAddress() {
        let api = #"var scriptUrl = 'https:\/\/www.youtube.com\/s\/player\/e03ac44d\/www-widgetapi.vflset\/www-widgetapi.js';try{var ttPolicy=window.t"#
        let version = PlayerChallenge.playerVersion(inIframeAPI: api) ?? ""
        #expect(PlayerChallenge.playerURL(version: version)?.path == "/s/player/e03ac44d/player_ias.vflset/en_US/base.js")
        #expect(PlayerChallenge.playerURL(version: version, file: .tcl)?.path == "/s/player/e03ac44d/player_ias_tcl.vflset/en_US/base.js")
        #expect(PlayerChallenge.playerURL(version: "../evil", file: .tcl) == nil)
    }

    /// The pure parts of `PlayerSource`: solving the TV client's challenges.
    @Test func playerChallenge() {
        #expect(PlayerChallenge.playerVersion(inIframeAPI: #"var scriptUrl = 'https:\/\/www.youtube.com\/s\/player\/fad7e4e9\/www-widgetapi.vflset\/www-widgetapi.js';"#) == "fad7e4e9")
        #expect(PlayerChallenge.playerVersion(inIframeAPI: "nothing here") == nil)
        #expect(PlayerChallenge.playerURL(version: "fad7e4e9")?.absoluteString == "https://www.youtube.com/s/player/fad7e4e9/player_ias.vflset/en_US/base.js")
        #expect(PlayerChallenge.playerURL(version: "../evil") == nil)

        let plain = "https://rr1---sn-x.googlevideo.com/videoplayback?expire=1&itag=721&n=AAAAAAAAAAAAAAAAA&sig=abc%3D&lsig=x"
        let cipherURL = "https://rr1---sn-x.googlevideo.com/videoplayback?expire=1&itag=141&n=BBBBBBBBBBBBBBBBB"
        let cipher = "s=SIGSIG%2Bsig%3D%3D&sp=sig&url=" + cipherURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let response: [String: Any] = ["streamingData": ["adaptiveFormats": [["itag": 721, "url": plain], ["itag": 141, "signatureCipher": cipher],
                                                                             ["itag": 140, "url": plain]]]]
        let data = try! JSONSerialization.data(withJSONObject: response)
        let found = PlayerChallenge.challenges(in: data)
        #expect(found.n == ["AAAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBBB"] && found.sig == ["SIGSIG+sig=="], "\(found)")

        let output: [String: Any] = ["type": "result", "responses": [
            ["type": "result", "data": ["AAAAAAAAAAAAAAAAA": "aaaa", "BBBBBBBBBBBBBBBBB": "bbbb"]],
            ["type": "result", "data": ["SIGSIG+sig==": "solved+/="]]]]
        guard let solutions = PlayerChallenge.solutions(output, n: found.n, sig: found.sig) else { Issue.record("The solver's answer reads"); return }
        #expect(solutions.n["AAAAAAAAAAAAAAAAA"] == "aaaa" && solutions.sig["SIGSIG+sig=="] == "solved+/=")
        // A challenge the solver hands back unchanged, or leaves out, is unsolved.
        #expect(PlayerChallenge.solutions(["type": "result", "responses": [["type": "result", "data": ["AAAAAAAAAAAAAAAAA": "AAAAAAAAAAAAAAAAA"]]]],
                                               n: ["AAAAAAAAAAAAAAAAA"], sig: []) == nil)
        #expect(PlayerChallenge.solutions(["type": "result", "responses": [["type": "error", "error": "x"]]], n: ["A"], sig: []) == nil)

        let signed = PlayerChallenge.deciphered(["signatureCipher": cipher], with: solutions)
        #expect(signed == cipherURL + "&sig=solved%2B%2F%3D", "\(signed ?? "nil")")
        #expect(PlayerChallenge.deciphered(["signatureCipher": cipher], with: PlayerChallenge.Solutions()) == nil)

        let replaced = PlayerChallenge.replacingN(in: URL(string: plain)!, with: "aaaa")!.absoluteString
        #expect(replaced == plain.replacingOccurrences(of: "n=AAAAAAAAAAAAAAAAA", with: "n=aaaa"), Comment(rawValue: replaced))

        let request = PlayerChallenge.solverRequest(player: nil, preprocessed: "p", n: ["A"], sig: [])
        #expect(request["type"] as? String == "preprocessed" && (request["requests"] as? [[String: Any]])?.count == 1)
        let first = PlayerChallenge.solverRequest(player: "js", preprocessed: nil, n: [], sig: [])
        #expect(first["type"] as? String == "player" && first["output_preprocessed"] as? Bool == true)

        // Recorded TV xtags: the original track's voice-boost copy is left out; the original, its DRC copy and a dub stay.
        #expect(PlayerChallenge.isVoiceBoost(["xtags": "ChEKBWFjb250EghvcmlnaW5hbAoNCgRsYW5nEgVlbi1VUwoHCgJ2YhIBMQ"]))
        #expect(PlayerChallenge.isVoiceBoost(["xtags": "CgcKAnZiEgEx"]))
        #expect(!PlayerChallenge.isVoiceBoost(["xtags": "ChEKBWFjb250EghvcmlnaW5hbAoNCgRsYW5nEgVlbi1VUw"]))
        #expect(!PlayerChallenge.isVoiceBoost(["xtags": "CggKA2RyYxIBMQ"]) && !PlayerChallenge.isVoiceBoost([:]))
        #expect(!PlayerChallenge.isVoiceBoost(["xtags": "ChQKBWFjb250EgtkdWJiZWQtYXV0bwoKCgRsYW5nEgJhcg"]))

        let tv = try! JSONSerialization.data(withJSONObject: ["videoDetails": ["videoId": "abcdefghijk", "lengthSeconds": "10"]])
        let other = try! JSONSerialization.data(withJSONObject: ["videoDetails": ["videoId": "abcdefghijk", "title": "T", "author": "A"]])
        let merged = PlayerChallenge.mergingDetails(tv, from: other, videoID: "abcdefghijk").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let details = merged?["videoDetails"] as? [String: Any]
        #expect(details?["title"] as? String == "T" && details?["author"] as? String == "A" && details?["lengthSeconds"] as? String == "10")
        #expect(PlayerChallenge.mergingDetails(tv, from: other, videoID: "zzzzzzzzzzz") == nil)

        // A rejected session is answered as signed out, with no error: GFEEDBACK's `logged_in` says so.
        func answer(_ loggedIn: String?) -> Data {
            var params: [[String: String]] = [["key": "is_viewed_live", "value": "False"]]
            if let loggedIn { params.append(["key": "logged_in", "value": loggedIn]) }
            return try! JSONSerialization.data(withJSONObject: ["responseContext": ["serviceTrackingParams": [
                ["service": "CSI", "params": [["key": "c", "value": "TVHTML5"]]], ["service": "GFEEDBACK", "params": params]]]])
        }
        #expect(PlayerChallenge.loggedIn(answer("1")) == true && PlayerChallenge.loggedIn(answer("0")) == false)
        #expect(PlayerChallenge.loggedIn(answer(nil)) == nil && PlayerChallenge.loggedIn(Data("{}".utf8)) == nil)

        #expect(PlayerChallenge.endRange(contentLength: 770_000_000) == "bytes=769997952-769999999")
        #expect(PlayerChallenge.endRange(contentLength: 4000) == nil)
    }
}
