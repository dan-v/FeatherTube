import Foundation
import Testing

/// `scripts/tools.py`, which fetches the programs the app hands its session to. No network: its downloads are stood in for.
@Suite struct ToolsTests {
    /// Runs Python with tools.py loaded as `t`, its folder a scratch one holding what a finished setup left.
    private func python(_ body: String) throws -> String {
        let folder = ScratchFolder(), script = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../scripts/tools.py").standardized
        let setup = """
        import hashlib, importlib.util, io, json, pathlib, sys, zipfile
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location("t", sys.argv[1]); t = importlib.util.module_from_spec(spec); spec.loader.exec_module(t)
        t.ROOT = pathlib.Path(sys.argv[2]); t.VERSIONS = t.ROOT / "versions.json"
        t.TOOLS = {"resolver": t.ROOT / "resolver", "deno": t.ROOT / "deno"}
        helper, deno, asked = t.ROOT / "resolver/yt-dlp_macos", t.ROOT / "deno", []
        def download(repo, tag, name, checksums):
            asked.append(repo); data = io.BytesIO()
            with zipfile.ZipFile(data, "w") as package: package.writestr("deno" if "deno" in repo else "yt-dlp_macos", "published")
            return data.getvalue()
        t.release = lambda repo: "1"; t.verified_download = download
        t.install(); t.verify(); assert len(asked) == 2; asked.clear()

        """
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", setup + body, script.path, folder.url.path]
        process.standardOutput = output; process.standardError = output
        try process.run()
        let said = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, Comment(rawValue: said))
        return said
    }

    @Test func settingUpAgainReplacesAToolThatChanged() throws {
        _ = try python("""
        t.install(); assert asked == [], "nothing changed, nothing fetched"
        for tool in (helper, deno):
            tool.write_text("something else")
            try: t.verify()
            except SystemExit: pass
            else: raise AssertionError("a changed tool passed")
            t.install(); t.verify()
            assert tool.read_text() == "published"
        assert len(asked) == 2, asked
        """)
    }
}
