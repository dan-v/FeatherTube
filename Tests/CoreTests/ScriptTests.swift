import Foundation
import Testing

/// `scripts/yt` in a made-up checkout: the programs it runs are stand-ins, and /Applications is a folder of its own.
private final class Checkout {
    let folder = ScratchFolder()
    /// What the last run printed.
    private(set) var said = ""

    /// PROGRAMS are shell scripts by name; any other the script asks for is this Mac's own.
    init(programs: [String: String], files: [String: String] = [:]) throws {
        try FileManager.default.copyItem(at: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts").standardized,
                                         to: folder.file("scripts"))
        let yt = try #require(read("scripts/yt"))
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
    func names(in name: String) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.file(name).path) }

    /// Its exit status. WHILE it runs, what it has printed so far. One that hangs is stopped, with all it started.
    func yt(_ arguments: String..., while running: (String) throws -> Void = { _ in }) throws -> Int32 {
        let process = Process(), output = Pipe()
        process.executableURL = folder.file("scripts/yt")
        process.arguments = arguments
        process.environment = ["PATH": folder.file("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.url.path, "FEATHERTUBE_TOOLCHAIN": "1"]
        process.standardOutput = output; process.standardError = output
        try process.run()
        let group = process.processIdentifier, limit = DispatchWorkItem { kill(-group, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit)
        defer { limit.cancel() }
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
    private func appBuilder(python: String = "", others: [String: String] = [:]) throws -> Checkout {
        try Checkout(programs: [
            "swift": "mkdir -p .build/release; print new >.build/release/FeatherTube", "xcrun": "", "codesign": "", "security": "",
            "python3": "[[ $3 != swap ]] || exec /usr/bin/python3 \"$@\"\n" + python,
        ].merging(others) { $1 }, files: [
            "Resources/Info.plist": "", "Resources/HelperPlugins/plugin.py": "", ".tools/resolver/yt-dlp_macos": "", ".tools/deno": "deno", ".tools/versions.json": "{}",
            "LICENSE": "ours", "THIRD_PARTY.md": "theirs", installed: "old",
        ])
    }
    private let installed = "Applications/FeatherTube.app/Contents/MacOS/FeatherTube"

    @Test func anAppWhosePartsDontWorkIsntInstalled() throws {
        let checkout = try appBuilder(python: #"[[ $3 != try ]] || { print "tried ${4:t} $(<$4/Contents/MacOS/FeatherTube)"; exit 1; }"#)
        #expect(try checkout.yt("app") != 0 && checkout.said.contains("tried .FeatherTube.next new"), "\(checkout.said)")
        #expect(checkout.read(installed) == "old" && !checkout.said.contains("Built"))
    }

    @Test func aBuiltAppReplacesTheInstalledOne() throws {
        let checkout = try appBuilder()
        #expect(try checkout.yt("app") == 0, "\(checkout.said)")
        #expect(checkout.read(installed) == "new\n" && checkout.read("Applications/FeatherTube.app/Contents/Resources/deno") == "deno")
        #expect(checkout.read("Applications/FeatherTube.app/Contents/Resources/LICENSE") == "ours")
        #expect(checkout.read("Applications/FeatherTube.app/Contents/Resources/THIRD_PARTY.md") == "theirs")
        #expect(try checkout.names(in: "Applications") == ["FeatherTube.app"])
    }

    /// The builds kept to go back to are ones that passed, and the way back is checked before it's taken.
    @Test func aBuildThatFailedIsntOneToGoBackTo() throws {
        let checkout = try appBuilder(python: "[[ $3 != try || $(<$4/Contents/MacOS/FeatherTube) != broken ]]", others: [
            "swift": "mkdir -p .build/release; cp source .build/release/FeatherTube", "codesign": "[[ $1 != --verify || ! -e $4/damaged ]]",
        ])
        func build(_ source: String) throws -> Bool { try checkout.write(source, to: "source"); return try checkout.yt("app") == 0 }
        let built = "dist/FeatherTube.app/Contents/MacOS/FeatherTube"
        #expect(try build("first") && build("second"), "\(checkout.said)")
        #expect(try !build("broken") && checkout.read(built) == "second" && checkout.read(installed) == "second", "\(checkout.said)")
        let earlier = try checkout.names(in: "dist/Earlier builds")
        try #require(earlier.count == 1)
        try checkout.write("", to: "dist/Earlier builds/\(earlier[0])/damaged")
        #expect(try checkout.yt("app", "back") != 0 && checkout.read(built) == "second", "\(checkout.said)")
        try FileManager.default.removeItem(at: checkout.folder.file("dist/Earlier builds/\(earlier[0])/damaged"))
        #expect(try checkout.yt("app", "back") == 0 && checkout.read(built) == "first" && checkout.read(installed) == "first", "\(checkout.said)")
    }

    /// A full disk, or somebody who shuts the window: the app that was there still is.
    @Test func anInstallThatDoesntFinishLeavesTheInstalledApp() throws {
        for (program, end) in [("ditto", "mkdir -p $2/Contents; print 'No space left on device'; exit 1"), ("ditto", "mkdir -p $2/Contents; kill -9 $PPID"),
                               ("python3", "[[ $3 != swap ]] || kill -9 $PPID")] {
            let checkout = try appBuilder(others: [program: end])
            #expect(try checkout.yt("app") != 0)
            #expect(checkout.read(installed) == "old", "\(program): \(checkout.said)")
        }
    }

    // MARK: setup

    @Test func aFailedBuildIsntTakenForASolverThatIsTooOld() throws {
        let failing = try Checkout(programs: ["python3": "", "swift": "print 'error: no such module'; exit 1"])
        #expect(try failing.yt("setup") == 1 && !failing.said.contains("Playback will work"), "\(failing.said)")
        let old = try Checkout(programs: ["python3": "", "swift": "mkdir -p .build/release; ln -s /usr/bin/false .build/release/ResolveBench"])
        #expect(try old.yt("setup") == 0 && old.said.contains("Playback will work"), "\(old.said)")
    }

    // MARK: test

    /// `swift test` passes when there's nothing to run, and its last words are the same.
    private func tester(_ swift: String) throws -> Checkout {
        try Checkout(programs: ["swift": "print -r -- \"args: $*\"\n" + swift], files: ["Tests/OneTests/a.swift": "", "Tests/OtherTests/b.swift": "", "Tests/Fixtures/c": ""])
    }
    private let oneRan = "print '✔ Test run with 3 tests in 1 suite passed after 1 seconds.'\n"

    @Test func aTargetThatRanNothingFailsARunOfEverything() throws {
        let off = "print '➜ Test onlyNowAndThen() skipped.\n➜ Test cannotTell(it:) was cancelled after 2 seconds: \"a reason\"'"
        let whole = try tester(oneRan + oneRan + off)
        #expect(try whole.yt("test", "--skip-build") == 0 && whole.said.contains("args: test --skip-build --skip RealPlaybackTests\n"), "\(whole.said)")
        #expect(whole.said.contains("off          cannotTell, onlyNowAndThen\n"), "\(whole.said)")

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

    // MARK: check

    /// A checkout where every part of the check goes well, but for what BROKEN says instead.
    private func checker(_ broken: [String: String] = [:]) throws -> Checkout {
        try Checkout(programs: [
            "swift": """
            if [[ $1 == build ]]; then mkdir -p .build/bench/release; ln -sf /usr/bin/true .build/bench/release/bench; exit; fi
            print '✔ Test run with 3 tests in 1 suite passed after 1 seconds.\n✔ Suite RealPlaybackTests passed after 1 seconds.'
            [[ $* == *--filter* ]] || print '➜ Test onlyNowAndThen() skipped.'
            """,
            "nm": "print AppModel", "otool": "", "swiftc": "", "xcode-select": "", "xcrun": "[[ $1 == vtool ]] && print 'sdk 27.0' || print 27.0",
        ].merging(broken) { $1 }, files: ["Tests/OneTests/a.swift": "", "Sources/TubeCore/b.swift": "", "Sources/FeatherTube/c.swift": "", "Sources/App/main.swift": ""])
    }

    @Test func aCheckIsAsGoodAsItsWorstPart() throws {
        let good = try checker()
        #expect(try good.yt("check") == 0 && good.said.contains("off          onlyNowAndThen\nAll checks passed."), "\(good.said)")

        func warns(_ when: String) -> String { "[[ ! ( \(when) ) ]] || print \"${@[-1]}:1:2: warning: never used\"" }
        let flag = "print 'mov w8, #0x2d2d\nmovk w8, #0x6564, lsl #16\nmovk x8, #0x2d76, lsl #32'"
        for (part, problem, broken) in [
            ("Tests", "ran anything", ["swift": "[[ $1 == build || $* == *--filter* ]] && print 'Suite RealPlaybackTests passed' || print nothing"]),
            ("Warnings", "OneTests/a.swift:1:2: warning: never used", ["swiftc": warns("$* == *-DDEBUG*OneTests*")]),
            ("Warnings", "App/main.swift:1:2: warning: never used", ["swiftc": warns("$* == *-DDEBUG*App/main*")]),
            ("Warnings", "FeatherTube/c.swift:1:2: warning: never used", ["swiftc": warns("$* == *FeatherTube/* && $* != *-D*")]),
            ("Shipping binary", "Harness symbols", ["nm": "print 'AppModel\nDevHarness'"]),
            ("Shipping binary", "No symbols to read", ["nm": "print stripped"]),
            ("Shipping binary", "A --dev- flag", ["otool": flag]),
            ("Shipping binary", "built with the macOS 14 SDK, not 27", ["xcrun": "[[ $1 == vtool ]] && print 'sdk 14.0' || print 27.0"]),
        ] {
            let bad = try checker(broken)
            #expect(try bad.yt("check") == 1 && bad.said.contains("s  \(part) (exit 1)\n") && bad.said.contains(problem), "\(bad.said)")
        }
    }

    // MARK: bench

    /// They speak to an app of their own over a pipe, which waits forever for somebody who isn't there.
    @Test func aBenchmarkWhoseAppQuitEndsAndStopsWhatItStarted() throws {
        for name in ["motion", "redraws", "scroll"] {
            let checkout = try Checkout(programs: ["open": "mkfifo .build/dev/fifo; print open >>log", "pkill": "print stop >>log", "sleep": ""],
                                        files: ["docs/performance/\(name)-budgets.json": "{}", ".build/dev-home/library": ""])
            #expect(try checkout.yt("bench", name, "--no-build") == 1 && checkout.said.contains("the development app died"), "\(name): \(checkout.said)")
            #expect(checkout.read("log") == "stop\nopen\nstop\n")
        }
    }

    @Test func aPlayerThatWasAskedForIsMeasuredOrMissed() throws {
        let checkout = try Checkout(programs: ["swift": "print 'error: no such module'; exit 1"])
        #expect(try checkout.yt("bench", "players", "--only", "chorme") == 1 && checkout.said.contains("Not found: chorme"), "\(checkout.said)")
        #expect(try checkout.yt("bench", "players", "--only", "lite") == 1 && checkout.said.contains("no such module"), "a checkout's first build comes first: \(checkout.said)")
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
