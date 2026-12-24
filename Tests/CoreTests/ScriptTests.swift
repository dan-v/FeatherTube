import Foundation
import Testing

/// `scripts/yt` in a made-up checkout: the programs it runs are stand-ins, and /Applications is a folder of its own.
private final class Checkout {
    let folder = ScratchFolder()
    /// What the last run printed.
    private(set) var said = ""

    /// PROGRAMS are shell scripts by name; any other the script asks for is this Mac's own.
    init(programs: [String: String], files: [String: String] = [:]) throws {
        let scripts = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts").standardized
        let yt = try String(contentsOf: scripts.appending(path: "yt"), encoding: .utf8)
            .replacing("/Applications/", with: folder.file("Applications").path + "/")
            .replacing(/lsregister=\S+/, with: "lsregister=/usr/bin/true")
        try write(yt, to: "scripts/yt", runs: true)
        try write("", to: "scripts/toolchain.sh")
        for (name, body) in programs { try write("#!/bin/zsh\nset -eu\n" + body, to: "bin/\(name)", runs: true) }
        for (name, text) in files { try write(text, to: name) }
    }
    func write(_ text: String, to name: String, runs: Bool = false) throws {
        let file = folder.file(name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        if runs { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
    }
    func read(_ name: String) -> String? { try? String(contentsOf: folder.file(name), encoding: .utf8) }

    /// Its exit status. WHILE it runs, what it has printed so far.
    func yt(_ arguments: String..., while running: (String) throws -> Void = { _ in }) throws -> Int32 {
        let process = Process(), output = Pipe()
        process.executableURL = folder.file("scripts/yt")
        process.arguments = arguments
        process.environment = ["PATH": folder.file("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.url.path, "FEATHERTUBE_TOOLCHAIN": "1"]
        process.standardOutput = output; process.standardError = output
        try process.run()
        var data = Data()
        while case let more = output.fileHandleForReading.availableData, !more.isEmpty {
            data += more
            said = String(decoding: data, as: UTF8.self)
            try running(said)
        }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// One at a time: each holds a thread while its programs run.
@Suite(.serialized) struct ScriptTests {
    // MARK: app

    /// Builds an app without a compiler. PYTHON is what tools.py's two checks do.
    private func appBuilder(python: String = "", ditto: String? = nil) throws -> Checkout {
        var programs = ["swift": "mkdir -p .build/release; print new >.build/release/FeatherTube", "python3": python, "xcrun": "", "codesign": "", "security": ""]
        programs["ditto"] = ditto
        return try Checkout(programs: programs, files: [
            "Resources/Info.plist": "", "Resources/HelperPlugins/plugin.py": "", ".tools/resolver/yt-dlp_macos": "", ".tools/deno": "deno", ".tools/versions.json": "{}",
            installed: "old",
        ])
    }
    private let installed = "Applications/FeatherTube.app/Contents/MacOS/FeatherTube"

    @Test func anAppWhosePartsDontWorkIsntInstalled() throws {
        let checkout = try appBuilder(python: #"[[ $3 != try ]] || { print "tried ${4:t} $(<$4/Contents/MacOS/FeatherTube)"; exit 1; }"#)
        #expect(try checkout.yt("app") != 0 && checkout.said.contains("tried FeatherTube.app new"), "\(checkout.said)")
        #expect(checkout.read(installed) == "old" && !checkout.said.contains("Built"))
    }

    @Test func aBuiltAppReplacesTheInstalledOne() throws {
        let checkout = try appBuilder()
        #expect(try checkout.yt("app") == 0, "\(checkout.said)")
        #expect(checkout.read(installed) == "new\n" && checkout.read("Applications/FeatherTube.app/Contents/Resources/deno") == "deno")
    }

    // MARK: test

    /// `swift test` passes when there's nothing to run, and its last words are the same.
    private func tester(_ swift: String) throws -> Checkout {
        try Checkout(programs: ["swift": "print -r -- \"args: $*\"\n" + swift], files: ["Tests/OneTests/a.swift": "", "Tests/OtherTests/b.swift": "", "Tests/Fixtures/c": ""])
    }
    private let oneRan = "print '✔ Test run with 3 tests in 1 suite passed after 1 seconds.'\n"

    @Test func aTargetThatRanNothingFailsARunOfEverything() throws {
        let whole = try tester(oneRan + oneRan + "print '➜ Test onlyNowAndThen() skipped.'")
        #expect(try whole.yt("test", "--skip-build") == 0 && whole.said.contains("args: test --skip-build --skip RealPlaybackTests\n"), "\(whole.said)")
        #expect(whole.said.contains("off          onlyNowAndThen\n"), "\(whole.said)")

        let half = try tester(oneRan + "print '✔ Test run with 0 tests in 0 suites passed after 0 seconds.'")
        #expect(try half.yt("test") == 1 && half.said.contains("error: 1 of 2 test targets ran anything"), "\(half.said)")
        #expect(try half.yt("test", "--skip-build", "--filter", "Some") == 0, "but a run of some is left as it is: \(half.said)")
        #expect(half.said.contains("args: test --skip-build --filter Some\n"), "\(half.said)")
        #expect(try half.yt("test", "playback") == 1 && half.said.contains("error: RealPlaybackTests ran nothing"), "\(half.said)")

        let failing = try tester(oneRan + oneRan + "exit 3")
        #expect(try failing.yt("test") == 3)
    }

    /// A run that hangs is stopped from outside, and what it printed is all there is to go by.
    @Test func aTestRunIsShownAsItGoes() throws {
        let checkout = try tester("print '◇ Test slow() started.'\nfor i in {1..400}; do [[ ! -e seen ]] || break; sleep 0.05; done\n[[ -e seen ]]\n" + oneRan + oneRan)
        let status = try checkout.yt("test", while: { if $0.contains("slow() started") { try checkout.write("", to: "seen") } })
        #expect(status == 0, "\(checkout.said)")
    }

    // MARK: fixtures

    /// Records without the network: a new search and nothing else, though the parsers' tests need every recording there was. PARSERS is what
    /// those tests do then.
    private func recorder(parsers: String = #"print "✔ Suite FixtureTests passed after 1 seconds.""#) throws -> Checkout {
        try Checkout(programs: [
            "python3": #"[[ $* != *--out* ]] || for folder in ${@[-1]} ${@[-3]}; do print -n new >$folder/search.json; print -n new >$folder/manifest.json; done"#,
            "swift": #"""
            [[ $* != *writesTheRecordersTokens* ]] || exit 0
            for name in search player-tv player-bot-check solver-release; do ls $FEATHERTUBE_FIXTURES/$name.json* >/dev/null; done
            """# + "\n" + parsers,
        ], files: Dictionary(uniqueKeysWithValues: recordings.map { ($0, "old") }))
    }
    private let recordings = ["search.json", "player-tv.json.gz", "player-bot-check.json", "solver-release.json.gz", "manifest.json"].map { "Tests/Fixtures/" + $0 }

    @Test func recordingsYouTubeDidntGiveThisTimeAreKept() throws {
        let checkout = try recorder()
        #expect(try checkout.yt("fixtures", "--check") == 0, "\(checkout.said)")
        #expect(recordings.map(checkout.read) == ["old", "old", "old", "old", "old"], "a check changes nothing")
        #expect(try checkout.yt("fixtures") == 0, "\(checkout.said)")
        #expect(recordings.map(checkout.read) == ["new", "old", "old", "old", "new"])
        #expect(checkout.said.contains("the last ones stand in: player-bot-check.json, player-tv.json, solver-release.json"), "\(checkout.said)")
    }

    @Test func recordingsAParserCantReadReplaceNothing() throws {
        for parsers in ["print '✘ Test aSearchPage() failed after 1 seconds.'; exit 1", "print 'and nothing ran'"] {
            let checkout = try recorder(parsers: parsers)
            #expect(try checkout.yt("fixtures") == 1 && checkout.said.contains("Tests/Fixtures is unchanged"), "\(checkout.said)")
            #expect(recordings.map(checkout.read) == ["old", "old", "old", "old", "old"])
        }
    }
}
