#!/usr/bin/env python3
"""The playback helper and its runtime, in .tools/ (`scripts/yt setup`, `scripts/yt app`).

  tools.py install   yt-dlp's and Deno's latest official releases, against the checksums they publish
  tools.py verify    refuses tools that changed since: whatever ends up in .tools/ between setup and a build mustn't ship with
                     the session's cookies
"""
import hashlib
import io
import json
import os
from pathlib import Path
import platform
import shutil
import sys
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parent.parent / ".tools"
VERSIONS = ROOT / "versions.json"
TOOLS = {"resolver": ROOT / "resolver", "deno": ROOT / "deno"}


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
    checksum_lines = fetch(base + checksum_name).decode().splitlines()
    expected = next(line.split()[0] for line in checksum_lines
                    if line.split()[-1].lstrip("*") == name)
    if hashlib.sha256(data).hexdigest() != expected:
        raise RuntimeError(f"Checksum mismatch: {name}")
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


def install():
    ROOT.mkdir(exist_ok=True)
    versions = json.loads(VERSIONS.read_text()) if VERSIONS.exists() else {}
    # Kept only if it's what was downloaded: hashed again below, a tool that changed since would pass from then on.
    changed = changed_since_setup(versions)
    yt_tag = release("yt-dlp/yt-dlp")
    if versions.get("yt-dlp") != yt_tag or "resolver" in changed:
        binary = verified_download("yt-dlp/yt-dlp", yt_tag, "yt-dlp_macos.zip", "SHA2-256SUMS")
        directory = ROOT / "resolver"
        if directory.exists(): shutil.rmtree(directory)
        directory.mkdir()
        with zipfile.ZipFile(io.BytesIO(binary)) as package:
            for item in package.infolist():
                target = (directory / item.filename).resolve()
                if not target.is_relative_to(directory.resolve()): raise RuntimeError("Invalid release archive path")
                package.extract(item, directory)
                mode = (item.external_attr >> 16) & 0o777
                if mode: target.chmod(mode)
    versions["yt-dlp"] = yt_tag
    # The helper's EJS solver scripts, which the app also runs itself (NativePremium): their checksums as unpacked from the verified
    # release, so the app runs exactly these and stays on the helper's path if they're missing or changed.
    solver = ROOT / "resolver/_internal/yt_dlp_ejs/yt/solver"
    versions["ejs"] = {name: hashlib.sha256((solver / name).read_bytes()).hexdigest()
                       for name in ("lib.min.js", "core.min.js") if (solver / name).exists()}

    deno_tag = release("denoland/deno")
    arch = "aarch64" if platform.machine() == "arm64" else "x86_64"
    archive = f"deno-{arch}-apple-darwin.zip"
    if versions.get("deno") != deno_tag or "deno" in changed:
        data = verified_download("denoland/deno", deno_tag, archive, archive + ".sha256sum")
        with zipfile.ZipFile(io.BytesIO(data)) as package:
            (ROOT / "deno").write_bytes(package.read("deno"))
    (ROOT / "deno").chmod(0o755)
    versions["deno"] = deno_tag
    versions["files"] = installed()
    VERSIONS.write_text(json.dumps(versions, indent=2) + "\n")
    print("Verified tools installed in .tools/.")


def changed_since_setup(versions):
    """The tools that are missing, or aren't what setup recorded."""
    recorded, now = versions.get("files", {}), installed()
    return [name for name in TOOLS if name not in recorded or now.get(name) != recorded[name]]


def verify():
    changed = changed_since_setup(json.loads(VERSIONS.read_text()) if VERSIONS.exists() else {})
    if changed:
        sys.exit(f"error: {', '.join(changed)} in .tools/ isn't what setup verified. Run scripts/yt setup again.")


if __name__ == "__main__":
    {"install": install, "verify": verify}[sys.argv[1]]()
