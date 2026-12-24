import Foundation
@testable import TestSupport
@testable import FeatherTube

/// Stands where the playback helper (yt-dlp) does: a script that answers what the test left for it.
@MainActor final class StandInHelper {
    static let shared = StandInHelper()
    private let folder = TestMedia.folder.appending(path: "Helper", directoryHint: .isDirectory)
    private func file(_ name: String) -> URL { folder.appending(path: name) }

    private init() {
        // One line per run in `runs`: what it was asked.
        let script = """
        #!/bin/sh
        d="${0%/*}"
        echo "$*" >> "$d/runs"
        echo "$TMPDIR" > "$d/temporary"
        [ -e "$d/stubborn" ] && trap '' TERM
        while [ -e "$d/hold" ]; do sleep 0.02; done
        [ -e "$d/stubborn" ] && sleep 0.3
        [ -e "$d/warning" ] && cat "$d/warning" >&2
        [ -e "$d/signedout" ] && { echo "ERROR: The provided YouTube account cookies are no longer valid." >&2; exit 1; }
        [ -e "$d/next" ] && { mv "$d/next" "$d/given"; cat "$d/given"; exit 0; }
        cat "$d/answer"

        """
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! Data(script.utf8).write(to: file("helper"))
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file("helper").path)
        setenv("FEATHERTUBE_YTDLP", file("helper").path, 1)
    }

    func reset() {
        for name in ["runs", "hold", "stubborn", "signedout", "next", "given", "answer", "warning", "temporary"] { try? FileManager.default.removeItem(at: file(name)) }
    }
    private func lines(_ name: String) -> [String] { ((try? String(contentsOf: file(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func flag(_ name: String, _ on: Bool) {
        if on { try? Data().write(to: file(name)) } else { try? FileManager.default.removeItem(at: file(name)) }
    }
    var runs: Int { lines("runs").count }
    var lastAsked: String { lines("runs").last ?? "" }
    /// Where its last run was told to keep temporary files.
    var temporaryFolder: String? { lines("temporary").first }
    /// What it answers, and what it answers once, before that.
    var answer = Data() { didSet { try? answer.write(to: file("answer")) } }
    func answerOnce(_ data: Data) { try? data.write(to: file("next")) }
    /// What it says beside every answer.
    func warn(_ text: String) { try? Data(text.utf8).write(to: file("warning")) }
    /// It starts and doesn't answer until this is off.
    var holds = false { didSet { flag("hold", holds) } }
    /// It finds that YouTube no longer takes the session.
    var signedOut = false { didSet { flag("signedout", signedOut) } }
    /// It takes a moment and won't be told to stop, as a busy one doesn't.
    var stubborn = false { didSet { flag("stubborn", stubborn) } }
}
