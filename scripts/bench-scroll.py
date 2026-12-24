#!/usr/bin/env python3
"""Scrolls a fully loaded feed and fails if frame pacing or CPU exceeds docs/performance/scroll-budgets.json.

The wait before measuring matters: until the pictures arrive, a feed scrolls far faster than it ever will again.
The feed is made up (made-up-home.py) when .build/dev-home has none. Run alone and with the screen unlocked: other load skews every number.
"""
import json, pathlib, re, statistics, subprocess, sys, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEV = [str(ROOT / "scripts/yt"), "dev"]
OUTPUT = ROOT / ".build/dev/fifo.out"
BUDGETS = json.loads((ROOT / "docs/performance/scroll-budgets.json").read_text())
SETTLE, SECONDS, RUNS = 45, 8, 3
CARDS = 12   # drawn at least, in a 1440 by 900 window
PATTERN = re.compile(r"([\d.]+) fps, median ([\d.]+) ms, p99 ([\d.]+) ms, worst ([\d.]+) ms, hitches \d+ \(([\d.]+)%\), cpu (\d+)%, bodies \d+, height (\d+)")


def dev(*args):
    subprocess.run([*DEV, *args], check=True, stdout=subprocess.DEVNULL)


def measure(speed):
    runs = []
    for _ in range(RUNS):
        dev("c", f"scrollbench {SECONDS} {speed}")
        time.sleep(SECONDS + 1)
        match = PATTERN.search(OUTPUT.read_text().splitlines()[-1])
        if not match:
            sys.exit("The benchmark gave no result: " + OUTPUT.read_text().splitlines()[-1])
        runs.append(dict(zip(("fps", "median_ms", "p99_ms", "worst_ms", "hitch_pct", "cpu_pct", "height"), map(float, match.groups()))))
        if runs[-1]["height"] < 5000:   # a sign-in page or an empty one scrolls beautifully
            sys.exit(f"This isn't a feed: the page is only {runs[-1]['height']:.0f} pt tall.")
        dev("c", "cards")   # nor does a page with nothing drawn on it cost anything
        shown = {key: int(value) for key, value in re.findall(r"(\w+)=(\d+)", OUTPUT.read_text().splitlines()[-1])}
        if shown.get("worded", 0) < CARDS or shown.get("pictured", 0) < shown["worded"] / 2:
            sys.exit(f"The feed isn't drawn where it was scrolled to: {shown}")
    return {key: statistics.median(run[key] for run in runs) for key in runs[0]}


def main():
    if "--no-build" not in sys.argv:
        subprocess.run([*DEV, "build", "release"], check=True)
    if not (ROOT / ".build/dev-home").exists():
        subprocess.run([sys.executable, str(ROOT / "scripts/made-up-home.py"), str(ROOT / ".build/dev-home")], check=True)
    dev("start", "--sample-account")
    time.sleep(4)
    dev("c", "page latest")
    time.sleep(SETTLE)
    # One pass first, so the numbers compare a warmed feed rather than however much was already decoded.
    dev("c", f"scrollbench {SECONDS} 1800")
    time.sleep(SECONDS + 1)
    results, failed = {}, False
    for speed, budget in BUDGETS.items():
        results[speed] = measure(speed)
        for key, limit in budget.items():
            value = results[speed][key]
            over = value > limit
            failed = failed or over
            print(f"{speed} pt/s {key}: {value:.1f} (budget {limit}) {'OVER' if over else 'ok'}")
    dev("stop")
    (ROOT / ".build/dev/scroll-latest.json").write_text(json.dumps(results, indent=2))
    sys.exit(1 if failed else 0)


main()
