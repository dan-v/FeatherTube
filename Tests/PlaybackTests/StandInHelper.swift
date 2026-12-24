import Foundation
import TubeCore
@testable import FeatherTube

/// Stands where the playback helper (yt-dlp) does: a script that answers what the test left for it.
@MainActor final class StandInHelper {
    static let shared = StandInHelper()
    private let folder = AppFolders.support.appending(path: "Helper", directoryHint: .isDirectory)
    private func file(_ name: String) -> URL { folder.appending(path: name) }

    private init() {
        // One line per run in `runs`. `--check-saved-session` is the tests' own request, for how a refused session is retried.
        let script = """
        #!/bin/sh
        d="${0%/*}"
        echo run >> "$d/runs"
        echo "$TMPDIR" > "$d/temporary"
        [ -e "$d/stubborn" ] && trap '' TERM
        case " $* " in *" --check-saved-session "*)
          case " $* " in *" --cookies-from-browser "*)
            echo browser >> "$d/sign-ins"
            while [ $# -gt 1 ]; do [ "$1" = --cookies ] && cp "$d/cookies" "$2"; shift; done ;;
          *) echo saved >> "$d/sign-ins"
            [ -e "$d/rejects" ] && { echo "cookies have expired" >&2; exit 1; } ;;
          esac
          echo ok; exit 0 ;;
        esac
        while [ -e "$d/hold" ]; do sleep 0.02; done
        [ -e "$d/stubborn" ] && sleep 0.3
        [ -e "$d/next" ] && { mv "$d/next" "$d/given"; cat "$d/given"; exit 0; }
        cat "$d/answer"

        """
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! Data(script.utf8).write(to: file("helper"))
        try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file("helper").path)
        setenv("FEATHERTUBE_YTDLP", file("helper").path, 1)
    }

    func reset() {
        for name in ["runs", "hold", "stubborn", "sign-ins", "rejects", "next", "given", "answer", "cookies", "temporary"] { try? FileManager.default.removeItem(at: file(name)) }
    }
    private func lines(_ name: String) -> [String] { ((try? String(contentsOf: file(name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    private func flag(_ name: String, _ on: Bool) {
        if on { try? Data().write(to: file(name)) } else { try? FileManager.default.removeItem(at: file(name)) }
    }
    var runs: Int { lines("runs").count }
    /// Where its last run was told to keep temporary files.
    var temporaryFolder: String? { lines("temporary").first }
    /// How each `--check-saved-session` signed in: `saved` or `browser`.
    var signIns: [String] { lines("sign-ins") }
    /// What it answers, and what it answers once, before that.
    var answer = Data() { didSet { try? answer.write(to: file("answer")) } }
    func answerOnce(_ data: Data) { try? data.write(to: file("next")) }
    /// It starts and doesn't answer until this is off.
    var holds = false { didSet { flag("hold", holds) } }
    /// It takes a moment and won't be told to stop, as a busy one doesn't.
    var stubborn = false { didSet { flag("stubborn", stubborn) } }
    var rejectsSavedSession = false { didSet { flag("rejects", rejectsSavedSession) } }
    func exports(_ cookies: Data) { try? cookies.write(to: file("cookies")) }
}
