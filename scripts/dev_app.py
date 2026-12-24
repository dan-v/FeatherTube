"""The development app (scripts/yt dev) for the benchmarks that drive it: started, spoken to over its pipe, and stopped whatever happens."""
import contextlib
import errno
import os
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEV = [str(ROOT / "scripts/yt"), "dev"]
HOME = ROOT / ".build/dev-home"
EXECUTABLES = str(ROOT / ".build/FeatherTube Dev.app/Contents/MacOS")   # what `dev` starts and stops
PIPE, REPLIES = ROOT / ".build/dev/fifo", ROOT / ".build/dev/fifo.out"


class AppDied(Exception):
    """The development app quit (crashed) mid-run: the run has failed."""


def made_up_home():
    """A library for it to show, if it has none yet."""
    if not HOME.exists():
        subprocess.run([sys.executable, str(ROOT / "scripts/made-up-home.py"), str(HOME)], check=True)


@contextlib.contextmanager
def started(*arguments, build):
    """The app, running for as long as what's in the block does, however that ends."""
    if build:
        subprocess.run([*DEV, "build", "release"], check=True)
    try:
        subprocess.run([*DEV, "start", *arguments], check=True, stdout=subprocess.DEVNULL)
        yield
    except AppDied as died:
        reports = sorted(pathlib.Path.home().glob("Library/Logs/DiagnosticReports/FeatherTube-*.ips"), key=lambda p: p.stat().st_mtime)
        sys.exit(f"\nFAILED: the development app died mid-run ({died})."
                 + (f" Newest crash report: {reports[-1]}" if reports and time.time() - reports[-1].stat().st_mtime < 120 else ""))
    finally:
        subprocess.run([*DEV, "stop"])


def is_running():
    return subprocess.run(["pgrep", "-f", EXECUTABLES], stdout=subprocess.DEVNULL).returncode == 0


def said():
    """Every reply since it was started."""
    return REPLIES.read_text().splitlines() if REPLIES.exists() else []


def command(line, timeout=20.0):
    """Sends one harness command straight to the pipe and returns its reply, without the half-second pause of `dev c`. Opening a pipe
    nobody reads blocks forever, so it's opened without blocking: no reader within the timeout, or the app gone while waiting
    for the reply, means the app died, and the run stops there."""
    before, deadline = len(said()), time.monotonic() + timeout
    while True:
        try:
            pipe = os.open(PIPE, os.O_WRONLY | os.O_NONBLOCK)
            break
        except OSError as error:   # ENXIO: no reader yet (or any more); ENOENT: no pipe
            if error.errno not in (errno.ENXIO, errno.ENOENT):
                raise
            if not is_running() or time.monotonic() > deadline:
                raise AppDied(f"no reader on the pipe for {line!r}")
            time.sleep(0.05)
    try:
        os.write(pipe, (line + "\n").encode())
    finally:
        os.close(pipe)
    while time.monotonic() < deadline:
        for reply in said()[before:]:
            if reply.startswith(line + " => "):
                return reply[len(line) + 4:]
        if not is_running():
            raise AppDied(f"quit before answering {line!r}")
        time.sleep(0.01)
    sys.exit(f"No reply to {line!r}")
