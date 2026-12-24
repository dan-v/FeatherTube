import Foundation
import Testing

/// `scripts/tools.py`, which fetches the programs the app hands its session to. No network: GitHub is stood in for, and what it publishes
/// are scripts that answer as yt-dlp and Deno do. One at a time: each holds a thread while its programs run.
@Suite(.serialized) struct ToolsTests {
    /// Runs Python with tools.py loaded as `t`, its folder a scratch one holding what a finished setup left.
    private func python(_ body: String) throws {
        let folder = ScratchFolder(), script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/tools.py").standardized
        let setup = #"""
        import hashlib, importlib.util, io, json, os, pathlib, shutil, sys, time, zipfile
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("t", sys.argv[1]); t = importlib.util.module_from_spec(spec); spec.loader.exec_module(t)
        t.ROOT = pathlib.Path(sys.argv[2]); t.VERSIONS = t.ROOT / "versions.json"
        t.TOOLS = {"resolver": t.ROOT / "resolver", "deno": t.ROOT / "deno"}
        helper, deno, github, asked = t.ROOT / "resolver/yt-dlp_macos", t.ROOT / "deno", {}, []

        def fetch(url):
            asked.append(url); return github[url]
        t.fetch = fetch

        def publish(repo, tag, name, sums, files):
            data, base = io.BytesIO(), f"https://github.com/{repo}/releases/download/{tag}/"
            with zipfile.ZipFile(data, "w") as package:
                for path, text in files.items():
                    item = zipfile.ZipInfo(path); item.external_attr = 0o755 << 16; package.writestr(item, text)
            github[f"https://api.github.com/repos/{repo}/releases/latest"] = json.dumps({"tag_name": tag}).encode()
            github[base + name] = data.getvalue()
            github[base + sums] = f"{'0' * 64}  {name}.sig\n{hashlib.sha256(data.getvalue()).hexdigest()}  {name}\n".encode()

        starts = '#!/bin/sh\n[ "$FEATHERTUBE_SERVE" = 1 ] && [ -d "$4/plugins/yt_dlp_plugins" ] && echo \'{"id": null, "ready": true}\'\n'
        solves = '#!/bin/sh\ncase $(cat) in *"a library"*"a solver"*) echo \'{"ok":true}\';; *) echo \'{"ok":false}\';; esac\n'
        solver = {"_internal/yt_dlp_ejs/yt/solver/lib.min.js": "a library", "_internal/yt_dlp_ejs/yt/solver/core.min.js": "a solver"}
        def publish_helper(tag, files): publish("yt-dlp/yt-dlp", tag, "yt-dlp_macos.zip", "SHA2-256SUMS", files)
        def publish_deno(tag, text): publish("denoland/deno", tag, "deno-aarch64-apple-darwin.zip", "deno-aarch64-apple-darwin.zip.sha256sum", {"deno": text})
        def downloads(): return [url for url in asked if "/download/" in url]
        def refused(what, action):
            try: action()
            except SystemExit as error: assert what in str(error), f"{what!r} isn't in {str(error)!r}"
            else: raise AssertionError(f"not refused: {what}")

        publish_helper("1", {"yt-dlp_macos": starts, **solver}); publish_deno("1", solves)
        t.install(); t.verify(); assert len(downloads()) == 4; asked.clear()

        """#
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", setup + body, script.path, folder.url.path]
        process.standardOutput = output; process.standardError = output
        try process.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, Comment(rawValue: said))
    }

    @Test func settingUpAgainReplacesAToolThatChanged() throws {
        try python("""
        t.install(); assert downloads() == [], "nothing changed, nothing fetched"
        for tool, published in ((helper, starts), (deno, solves)):
            tool.write_text("something else")
            refused("isn't what setup verified", t.verify)
            t.install(); t.verify()
            assert tool.read_text() == published
        assert len(downloads()) == 4, asked
        """)
    }

    @Test func aDownloadThatIsntWhatWasPublishedIsRefused() throws {
        try python(#"""
        before, base = t.installed(), "https://github.com/yt-dlp/yt-dlp/releases/download/2/"
        def published(files={"yt-dlp_macos": starts, **solver}):
            publish_helper("2", files)
            return github[base + "yt-dlp_macos.zip"], github[base + "SHA2-256SUMS"]
        archive, sums = published()
        github[base + "yt-dlp_macos.zip"] = archive + b"and more"; refused("isn't what SHA2-256SUMS says was published", t.install)
        github[base + "yt-dlp_macos.zip"] = archive
        github[base + "SHA2-256SUMS"] = sums.replace(b"  yt-dlp_macos.zip\n", b"  yt-dlp_osx.zip\n"); refused("has no checksum for yt-dlp_macos.zip", t.install)
        published({"yt-dlp_macos": starts, "../deno": "not Deno", **solver}); refused("outside its folder: ../deno", t.install)
        assert t.installed() == before; t.verify()
        published(); github[base + "SHA2-256SUMS"] = b"\n" + sums.replace(b"  ", b" *")
        t.install(); assert json.loads(t.VERSIONS.read_text())["yt-dlp"] == "2"
        """#)
    }

    /// What a new release renamed, moved or broke is said, and the tools that work stay.
    @Test func anUpdateThatDoesntWorkLeavesTheToolsThatDo() throws {
        try python(#"""
        before = t.installed()
        for what, files in {
            "looks for yt-dlp_macos": {"yt-dlp_macos_arm64": starts, **solver},
            "looks for core.min.js": {"yt-dlp_macos": starts, "_internal/yt_dlp_ejs/yt/solver/lib.min.js": "a library"},
            "No module named 'moved'": {"yt-dlp_macos": starts + "echo \"Traceback: No module named 'moved'\" >&2\n", **solver},
            "status 3": {"yt-dlp_macos": starts + "exit 3\n", **solver},
            "can't be run": {"yt-dlp_macos": "not a program", **solver},
            "Deno doesn't run the solver": {"yt-dlp_macos": starts, **{file: "another way to say it" for file in solver}},
        }.items():
            publish_helper("2", files)
            refused(what, t.install)
            assert t.installed() == before; t.verify()
        publish_helper("2", {"yt-dlp_macos": starts, **solver}); publish_deno("2", solves + "# newer\n")
        t.install(); t.verify()
        assert t.installed() != before and json.loads(t.VERSIONS.read_text())["deno"] == "2"
        assert not list(t.ROOT.glob("tmp*")), "nothing is left of the ones that didn't work"
        """#)
    }

    /// Stopped once its time is up, with whatever it started.
    @Test func aHelperThatHangsIsStopped() throws {
        try python(#"""
        t.LIMIT, child = 2, t.ROOT / "child"
        publish_helper("2", {"yt-dlp_macos": f"#!/bin/sh\nsleep 600 >/dev/null 2>&1 & echo $! >'{child}'\nwait\n", **solver})
        refused("stopped after 2 seconds", t.install)
        def runs():
            try: os.kill(int(child.read_text()), 0)
            except (FileNotFoundError, ProcessLookupError): return False
            return True
        deadline = time.monotonic() + 20
        while runs() and time.monotonic() < deadline: time.sleep(0.01)
        assert not runs(), "what it started goes with it"
        """#)
    }

    /// The app that was built, with its own copies: they were put together and signed since setup tried them.
    @Test func anAppWhosePartsDontWorkIsRefused() throws {
        try python("""
        app = t.ROOT / "An app.app"; parts = app / "Contents/Resources"
        shutil.copytree(t.TOOLS["resolver"], parts / "Resolver"); shutil.copy(deno, parts / "deno"); shutil.copytree(t.PLUGINS, parts / "HelperPlugins")
        shutil.rmtree(t.TOOLS["resolver"]); deno.unlink()
        t.try_app(app)
        (parts / "deno").write_text(solves.replace("true", "false"))
        refused("Deno doesn't run the solver", lambda: t.try_app(app))
        shutil.rmtree(parts / "HelperPlugins")
        refused("looks for feathertube_jsc_worker.js", lambda: t.try_app(app))
        """)
    }
}
