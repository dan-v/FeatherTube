#!/usr/bin/env python3
"""Startup, idle CPU and memory of the real app over a synthetic 300-video feed, judged against docs/performance/app-budgets.json.

Uses a throwaway data folder with no session, so no account requests, helper or real data are involved. It runs in the background
and never takes focus. Thumbnails can't be pointed anywhere local, so visible cards make a few cookieless requests to i.ytimg.com
for IDs that don't exist: memory here is the app without decoded artwork. The page has to list them and draw a screen of them, or
there's no result: an empty or signed-out app is lighter and quicker. CPU figures are process CPU time; wall-clock figures are
reported but not budgeted, because other load on the machine moves them a lot.
  scripts/yt bench app              compare with the budgets; exit 1 if any is exceeded
  scripts/yt bench app --runs N     launches to take the median of (default 3)
  scripts/yt bench app --write      re-baseline (do this on a quiet machine)
  scripts/yt bench app --no-build   use the development app already built
"""
import json, os, pathlib, re, shutil, signal, statistics, subprocess, sys, tempfile, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP = ROOT / ".build/FeatherTube Dev.app"
BUDGETS = ROOT / "docs/performance/app-budgets.json"
OUT = ROOT / ".build/dev"
HEADROOM = {"launch_cpu_s": 1.5, "settled_cpu_s": 1.5, "idle_cpu_pct": 3.0, "footprint_mb": 1.3, "rss_mb": 1.3}
FLOOR = {"idle_cpu_pct": 1.0}  # idle is near zero and read in 0.01 s steps; a multiple of it would only measure the clock
IDLE_SECONDS, SETTLE_SECONDS = 20, 12
UNBUDGETED = {"launch_wall_s"}
REFERENCE_DATE_OFFSET = 978307200  # JSONEncoder's default date is seconds since 2001
# In the feed; listed at least, once a channel's busy day is one card (about 150, by the time of day); and drawn at least, in a 1440 by 900 window.
VIDEOS, LISTED, CARDS = 300, 100, 12


def fixture(home):
    """A library.json as earlier versions saved it, which the app starts its cache from: 40 subscriptions and their Latest, read just now, so nothing is asked of the
    network. Empty thumbnails are fine."""
    support = home / "Application Support"
    support.mkdir(parents=True)
    now = time.time()
    channels = [{"id": f"UC{index:022d}", "title": f"Channel {index}"} for index in range(40)]
    videos = [{"id": f"v{index:010d}", "title": f"A fairly ordinary video title, number {index}", "channelID": f"UC{index % 40:022d}",
               "channelTitle": f"Channel {index % 40}", "duration": 600 + index, "timestamp": now - index * 3000} for index in range(VIDEOS)]
    (support / "library.json").write_text(json.dumps({"channels": channels, "channelsSynced": now - REFERENCE_DATE_OFFSET, "videos": videos,
                                                    "refreshed": now - REFERENCE_DATE_OFFSET, "channelPages": {}}))


def cpu_seconds(pid):
    text = subprocess.run(["ps", "-o", "cputime=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
    if not text:
        sys.exit("The app exited during the benchmark.")
    parts = [float(part) for part in text.split(":")]
    return sum(value * 60 ** position for position, value in enumerate(reversed(parts)))


def footprint_mb(pid):
    output = subprocess.run(["footprint", "--pid", str(pid), "--noCategories"], capture_output=True, text=True).stdout
    match = re.search(r"Footprint:\s*([\d.]+)\s*(KB|MB|GB)", output) or re.search(r"phys_footprint:\s*([\d.]+)\s*(KB|MB|GB)", output)
    if not match:
        return None
    return float(match[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[match[2]]


def launch_once():
    OUT.mkdir(parents=True, exist_ok=True)
    fifo, replies = OUT / "bench-fifo", OUT / "bench-fifo.out"
    replies.unlink(missing_ok=True)
    fifo.unlink(missing_ok=True)
    home = pathlib.Path(tempfile.mkdtemp(prefix="bench-home-", dir=ROOT / ".build"))
    binary = APP / "Contents/MacOS/FeatherTube"
    process = None
    try:
        fixture(home)
        began = time.monotonic()
        # Launch Services would take over the process; started directly it still gets a window, and it can't come forward.
        process = subprocess.Popen([str(binary), "--stay-in-background", "--sample-account", f"--dev-fifo={fifo}", f"--dev-home={home}", "--layout-size=1440x900", "--muted"],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        pid = process.pid

        def command(text, timeout=30):
            deadline = time.monotonic() + timeout
            before = replies.read_text().count("\n") if replies.exists() else 0
            while time.monotonic() < deadline:
                try:
                    descriptor = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
                    os.write(descriptor, (text + "\n").encode())
                    os.close(descriptor)
                    break
                except OSError:
                    time.sleep(0.01)
            while time.monotonic() < deadline:
                lines = replies.read_text().splitlines() if replies.exists() else []
                if len(lines) > before:
                    return lines[-1]
                time.sleep(0.005)
            sys.exit(f"No reply to {text!r}")

        while time.monotonic() - began < 30:
            if "|main|" in (reply := command("windows")) and "visible=true" in reply:
                break
            time.sleep(0.01)
        else:
            sys.exit("The window never appeared.")
        result = {"launch_wall_s": time.monotonic() - began, "launch_cpu_s": cpu_seconds(pid)}
        time.sleep(SETTLE_SECONDS)
        result["settled_cpu_s"] = cpu_seconds(pid)
        shown = dict((key, int(value)) for key, value in re.findall(r"(\w+)=(\d+)", command("cards")))
        if shown.get("videos", 0) < LISTED or shown.get("worded", 0) < CARDS:
            sys.exit(f"This isn't the feed it should be measuring: {shown}")
        started, wall = cpu_seconds(pid), time.monotonic()
        time.sleep(IDLE_SECONDS)
        result["idle_cpu_pct"] = (cpu_seconds(pid) - started) / (time.monotonic() - wall) * 100
        result["rss_mb"] = int(subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout) / 1024
        footprint = footprint_mb(pid)
        if footprint is not None:
            result["footprint_mb"] = footprint
        if "--shot" in sys.argv:
            print(command(f"shot {ROOT}/.build/dev/bench-shot.png"))
        return result
    finally:
        if process:
            process.send_signal(signal.SIGTERM)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
        shutil.rmtree(home, ignore_errors=True)


def main():
    runs = int(sys.argv[sys.argv.index("--runs") + 1]) if "--runs" in sys.argv else 3
    if "--no-build" not in sys.argv:
        subprocess.run([str(ROOT / "scripts/yt"), "dev", "build", "release"], check=True, stdout=subprocess.DEVNULL)
    samples = {}
    for _ in range(runs):
        for key, value in launch_once().items():
            samples.setdefault(key, []).append(value)
    medians = {key: statistics.median(values) for key, values in samples.items()}
    if "--write" in sys.argv:
        BUDGETS.write_text(json.dumps({key: max(round(medians[key] * factor, 2), FLOOR.get(key, 0)) for key, factor in HEADROOM.items() if key in medians}, indent=2) + "\n")
    budgets = json.loads(BUDGETS.read_text()) if BUDGETS.exists() else {}
    failed = []
    for key in sorted((budgets.keys() | medians.keys()) - UNBUDGETED):
        if key not in medians or key not in budgets or len(samples[key]) < runs:
            failed.append(key)
            print(f"{key:16} {'no budget' if key not in budgets else 'not measured in every launch'}")
            continue
        limit = budgets[key]
        over = medians[key] > limit
        failed += [key] if over else []
        print(f"{key:16} {medians[key]:9.2f}  samples {' '.join(f'{value:.2f}' for value in samples[key])}  budget {limit}  {'OVER' if over else 'ok'}")
    print(f"{'launch_wall_s':16} {medians['launch_wall_s']:9.2f}")
    print("App benchmarks within budget" if not failed else f"Over budget or missing: {', '.join(failed)}")
    sys.exit(1 if failed else 0)


main()
