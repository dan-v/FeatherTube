#!/usr/bin/env python3
"""The playback helper and its runtime, in .tools/ (`scripts/yt setup`, `scripts/yt app`).

  tools.py install   yt-dlp's and Deno's latest official releases, against the checksums they publish
  tools.py verify    refuses tools that changed since: whatever ends up in .tools/ between setup and a build mustn't ship with
                     the session's cookies
  tools.py try APP   refuses an app whose helper, plugins, Deno and solver don't start and work together
  tools.py swap A B  puts A where B is, and B where A was, in one step
"""
import contextlib
import ctypes
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import signal
import subprocess
import sys
import tempfile
import urllib.request
import zipfile

CHECKOUT = Path(__file__).resolve().parent.parent
PLUGINS = CHECKOUT / "Resources/HelperPlugins"
ROOT = CHECKOUT / ".tools"
VERSIONS = ROOT / "versions.json"
TOOLS = {"resolver": ROOT / "resolver", "deno": ROOT / "deno"}
# yt-dlp's EJS solver, in the helper's folder.
SOLVER = [Path("_internal/yt_dlp_ejs/yt/solver") / name for name in ("lib.min.js", "core.min.js")]
LIMIT = 60   # seconds for a program to start and answer: macOS looks through every file of one it has never run


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": "FeatherTube-development-setup"})
    # GitHub's API answers 60 anonymous requests an hour from one address, and a hosted runner shares its address.
    if url.startswith("https://api.github.com/") and (token := os.environ.get("GITHUB_TOKEN")):
        request.add_unredirected_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=90) as response:
        return response.read()


def release(repo):
    return json.loads(fetch(f"https://api.github.com/repos/{repo}/releases/latest"))["tag_name"]


def verified_download(repo, tag, name, checksum_name):
    base = f"https://github.com/{repo}/releases/download/{tag}/"
    print(f"Downloading {repo} {tag}: {name}", flush=True)
    data = fetch(base + name)
    published = {line.split()[-1].lstrip("*"): line.split()[0] for line in fetch(base + checksum_name).decode().splitlines() if line.strip()}
    if name not in published: sys.exit(f"error: {checksum_name} has no checksum for {name}.")
    if hashlib.sha256(data).hexdigest() != published[name]: sys.exit(f"error: {name} isn't what {checksum_name} says was published.")
    return data


def tree_hash(path: Path) -> str:
    """One SHA-256 over every file's path, mode and bytes."""
    digest = hashlib.sha256()
    files = [path] if path.is_file() else sorted(p for p in path.rglob("*") if p.is_file() or p.is_symlink())
    for file in files:
        relative = file.relative_to(path.parent).as_posix()
        digest.update(relative.encode() + b"\0")
        if file.is_symlink():
            digest.update(b"link\0" + os.readlink(file).encode() + b"\0")
            continue
        digest.update(oct(file.stat().st_mode & 0o777).encode() + b"\0")
        digest.update(hashlib.sha256(file.read_bytes()).digest())
    return digest.hexdigest()


def installed():
    return {name: tree_hash(path) for name, path in TOOLS.items() if path.exists()}


def unpack(archive, directory):
    with zipfile.ZipFile(io.BytesIO(archive)) as package:
        for item in package.infolist():
            target = (directory / item.filename).resolve()
            if not target.is_relative_to(directory.resolve()): sys.exit(f"error: The archive wants to write outside its folder: {item.filename}")
            package.extract(item, directory)
            mode = (item.external_attr >> 16) & 0o777
            if mode: target.chmod(mode)


def swap(new, old):
    """In one step: whenever this is stopped, there's something whole in both places."""
    if ctypes.CDLL(None, use_errno=True).renamex_np(os.fsencode(new), os.fsencode(old), 2):   # RENAME_SWAP in sys/stdio.h
        sys.exit(f"error: {old} can't be replaced: {os.strerror(ctypes.get_errno())}.")


def install():
    """The tools that are there stay until the new ones have worked."""
    ROOT.mkdir(exist_ok=True)
    versions = json.loads(VERSIONS.read_text()) if VERSIONS.exists() else {}
    # Kept only if it's what was downloaded: hashed again below, a tool that changed since would pass from then on.
    changed = changed_since_setup(versions)
    yt_tag, deno_tag = release("yt-dlp/yt-dlp"), release("denoland/deno")
    with tempfile.TemporaryDirectory(dir=ROOT) as scratch:
        new = {}
        if versions.get("yt-dlp") != yt_tag or "resolver" in changed:
            new["resolver"] = Path(scratch) / "resolver"
            unpack(verified_download("yt-dlp/yt-dlp", yt_tag, "yt-dlp_macos.zip", "SHA2-256SUMS"), new["resolver"])
        if versions.get("deno") != deno_tag or "deno" in changed:
            new["deno"] = Path(scratch) / "deno"
            arch = "aarch64" if platform.machine() == "arm64" else "x86_64"
            archive = f"deno-{arch}-apple-darwin.zip"
            with zipfile.ZipFile(io.BytesIO(verified_download("denoland/deno", deno_tag, archive, archive + ".sha256sum"))) as package:
                new["deno"].write_bytes(package.read("deno"))
            new["deno"].chmod(0o755)
        try_out(plugins=PLUGINS, **{**TOOLS, **new})
        for name, path in new.items():
            if TOOLS[name].exists(): swap(path, TOOLS[name])
            else: path.replace(TOOLS[name])
    # The solver's scripts are also run by the app itself (NativePremium): their checksums as unpacked from the verified release, so
    # it runs exactly these.
    ejs = {file.name: hashlib.sha256((TOOLS["resolver"] / file).read_bytes()).hexdigest() for file in SOLVER}
    VERSIONS.write_text(json.dumps({"yt-dlp": yt_tag, "ejs": ejs, "deno": deno_tag, "files": installed()}, indent=2) + "\n")
    print("Verified tools installed in .tools/.")


# MARK: trying them

def stop(process):
    """It and whatever it started: each program tried here has a process group of its own."""
    with contextlib.suppress(ProcessLookupError, PermissionError): os.killpg(process.pid, signal.SIGKILL)


def expect(wanted, problem, command, said="", **environment):
    """Goes on only if COMMAND answers `said` with `wanted` and ends by itself. It sees nothing of this person's, and nothing of it is
    left running."""
    with tempfile.TemporaryDirectory() as home:
        try:
            process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8", errors="replace",
                                       start_new_session=True, env={"HOME": home, "TMPDIR": home, "PATH": "/usr/bin:/bin", **environment})
        except OSError as error:
            sys.exit(f"error: {problem}\n{command[0]} can't be run: {error.strerror}.")
        try:
            answer, complaints = process.communicate(said, timeout=LIMIT)
            ending = f"It ended with status {process.returncode}." if process.returncode else ""
        except subprocess.TimeoutExpired:
            stop(process)
            answer, complaints = process.communicate()
            ending = f"It was stopped after {LIMIT} seconds."
        finally:
            stop(process)
    # yt-dlp leaves out a plugin it can't load and carries on: only the exception it prints says so.
    if ending or wanted not in answer or "Traceback" in complaints:
        said = (complaints.strip() or answer.strip())[:2000]   # Deno's can hold the whole solver
        sys.exit("\n".join(line for line in (f"error: {problem}", said, ending) if line))


def try_out(resolver, deno, plugins):
    """Starts them as the app does (WarmResolver, feathertube_serve.py), with no network and no account. The app makes do without a part
    that a new yt-dlp or Deno renamed, moved or changed, so without this the first to notice is somebody whose videos don't play."""
    helper, worker = resolver / "yt-dlp_macos", plugins / "plugins/yt_dlp_plugins/extractor/feathertube_jsc_worker.js"
    for file in (helper, *(resolver / file for file in SOLVER), deno, worker):
        if not file.is_file(): sys.exit(f"error: The app looks for {file.name} at {file}, and it isn't there.")
    # It says it's ready, finds nothing to read, and ends.
    expect('"ready": true', "The helper doesn't start with the app's plugins.",
           [helper, "--ignore-config", "--no-plugin-dirs", "--plugin-dirs", plugins, "--js-runtimes", f"deno:{deno}", "--", "feathertube:serve"],
           FEATHERTUBE_SERVE="1")
    # The solver, loaded as PlayerChallenge.solverSource does, in Deno with the options yt-dlp gives it. Asked for nothing, it answers with nothing.
    lib, core = ((resolver / file).read_text(encoding="utf-8") for file in SOLVER)
    question = {"prefix": f"{lib}\nglobalThis.require ??= (name) => (lib.lib ?? lib)[name];\n{core}",
                "data": {"type": "preprocessed", "preprocessed_player": "", "requests": []}}
    expect('"ok":true', "Deno doesn't run the solver.",
           [deno, "run", "--ext=js", "--no-code-cache", "--no-prompt", "--no-remote", "--no-lock", "--node-modules-dir=none", "--no-config", worker],
           json.dumps(question) + "\n")


def try_app(app):
    resources = Path(app) / "Contents/Resources"
    try_out(resources / "Resolver", resources / "deno", resources / "HelperPlugins")
    print("The helper starts with the app's plugins, and Deno runs the solver.")


def changed_since_setup(versions):
    """The tools that are missing, or aren't what setup recorded."""
    recorded, now = versions.get("files", {}), installed()
    return [name for name in TOOLS if name not in recorded or now.get(name) != recorded[name]]


def verify():
    changed = changed_since_setup(json.loads(VERSIONS.read_text()) if VERSIONS.exists() else {})
    if changed:
        sys.exit(f"error: {', '.join(changed)} in .tools/ isn't what setup verified. Run scripts/yt setup again.")


if __name__ == "__main__":
    {"install": install, "verify": verify, "try": try_app, "swap": swap}[sys.argv[1]](*sys.argv[2:])
