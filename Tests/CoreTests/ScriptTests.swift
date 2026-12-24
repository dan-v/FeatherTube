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

    /// Its exit status.
    func yt(_ arguments: String...) throws -> Int32 {
        let process = Process(), output = Pipe()
        process.executableURL = folder.file("scripts/yt")
        process.arguments = arguments
        process.environment = ["PATH": folder.file("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": folder.url.path, "FEATHERTUBE_TOOLCHAIN": "1"]
        process.standardOutput = output; process.standardError = output
        try process.run()
        said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus
    }
}

@Suite struct ScriptTests {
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
}
