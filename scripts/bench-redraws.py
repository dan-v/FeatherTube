#!/usr/bin/env python3
"""How many times the main views' bodies run for a few ordinary actions (what a library change redraws).

Drives the development app (scripts/yt dev) with its `redraws` counter: each scenario resets it, acts, waits until no page
request, next page or channel tab is loading, and reads it back. Scenarios run RUNS times; the median of each count is printed, and
judged against docs/performance/redraws-budgets.json: exit 1 if one is over, or if a view the budget names never drew at all.
A made-up signed-in library (`--sample-account`) in .build/dev-home, or what's there already: everything here only reads.
  scripts/yt bench redraws              build the harness app, start it, measure, stop it
  scripts/yt bench redraws --no-build   use the development app already built
  scripts/yt bench redraws --json PATH  also write the medians as JSON
  scripts/yt bench redraws --write      what this counts, with room, becomes the budget
Counts move with the network (a partial answer is one more redraw), so the budgets have room for that.
"""
import json, math, os, pathlib, re, sqlite3, statistics, subprocess, sys, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEV = [str(ROOT / "scripts/yt"), "dev"]
FIFO, REPLIES = ROOT / ".build/dev/fifo", ROOT / ".build/dev/fifo.out"
FEEDS = ROOT / ".build/dev-home/Application Support/feeds.sqlite"
BUDGETS = ROOT / "docs/performance/redraws-budgets.json"
RUNS = 3
# The pages and the chrome: rows and cards add up across every one on screen, and say more about the window than about a redraw.
JUDGED = ("FeedGrid", "FeedPageView", "FeedScreen", "MainView", "Sidebar", "SidebarList", "Toolbar")
CARDS = 12   # drawn at least, in a 1440 by 900 window


def command(text, timeout=20):
    before = REPLIES.read_text().count("\n") if REPLIES.exists() else 0
    descriptor = os.open(FIFO, os.O_WRONLY)
    os.write(descriptor, (text + "\n").encode())
    os.close(descriptor)
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        lines = REPLIES.read_text().splitlines() if REPLIES.exists() else []
        if len(lines) > before:
            return lines[before].split(" => ", 1)[-1]
        time.sleep(0.01)
    sys.exit(f"No reply to {text!r}")


def settle(quiet=1.0, timeout=60):
    """Until nothing is loading, then `quiet` more seconds for the last answer's redraws."""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline and "busy=true" in command("redraws"):
        time.sleep(0.1)
    time.sleep(quiet)


def counts():
    reply = command("redraws").split(" | ")[0]
    return {key: int(value) for key, value in re.findall(r"(\S+)=(\d+)", reply)}


def measured(act):
    command("redraws reset")
    act()
    settle()
    return counts()


def feeds(query):
    database = sqlite3.connect(f"file:{FEEDS}?mode=ro", uri=True)
    try:
        return [row[0] for row in database.execute(query)]
    finally:
        database.close()


def channels_without_cache():
    return feeds("SELECT id FROM channel WHERE id NOT IN (SELECT key FROM page) ORDER BY place")


def latest_ids():
    return feeds("SELECT id FROM video WHERE page = 'latest' ORDER BY published DESC LIMIT 12")


def judge(results):
    """Whether every scenario is within its budget, and drew what the budget says it draws."""
    budgets = json.loads(BUDGETS.read_text())
    wrong = [f"{name}: no {'budget' if name in results else 'result'}" for name in sorted(results.keys() ^ budgets.keys())]
    for name in results.keys() & budgets.keys():
        for view in JUDGED:   # one the budget doesn't name isn't drawn by that action, and mustn't start to be
            count, limit = results[name].get(view, 0), budgets[name].get(view, 0)
            if count > limit or (count == 0 and limit > 0):
                wrong.append(f"{name}: {view} drew {count:g} times (budget {limit})")
    print("\n".join(["Over budget or never drawn:", *sorted(wrong)]) if wrong else "Redraws within budget")
    return not wrong


def main():
    if "--no-build" not in sys.argv:
        subprocess.run([*DEV, "build", "release"], check=True, stdout=subprocess.DEVNULL)
    if not (ROOT / ".build/dev-home").exists():
        subprocess.run([sys.executable, str(ROOT / "scripts/made-up-home.py"), str(ROOT / ".build/dev-home")], check=True)
    subprocess.run([*DEV, "start", "--sample-account"], check=True, stdout=subprocess.DEVNULL)
    try:
        command("page latest"); settle(quiet=4)
        shown = {key: int(value) for key, value in re.findall(r"(\w+)=(\d+)", command("cards"))}
        if shown.get("worded", 0) < CARDS:
            sys.exit(f"This isn't a feed: {shown}")
        fresh_channels = iter(channels_without_cache())
        hover_ids = latest_ids()

        def refresh():
            command("refresh")

        def switch():
            # Latest -> History (yours, no request) -> Latest, as the sidebar would.
            command("page history"); time.sleep(1); command("page latest")

        def switch_home():
            command("page home"); settle(quiet=0.5); command("page latest")

        def channel_behind_latest():
            # A channel with no cached page: its first request and its Live tab start, then Latest comes back before they finish.
            command(f"page {next(fresh_channels)}"); time.sleep(0.4); command("channeltab live"); time.sleep(0.1); command("page latest")

        def channel_tab():
            command("channeltab about")

        def hover():
            for video in hover_ids[:6]:
                command(f"hover {video}"); time.sleep(0.4); command(f"hoverend {video}"); time.sleep(0.1)

        scenarios = [("refresh Latest", None, refresh), ("Latest > History > Latest", None, switch), ("Latest > Home > Latest", None, switch_home),
                     ("channel loading behind Latest", None, channel_behind_latest), ("hover six cards on Latest", None, hover),
                     ("channel About tab", "channel", channel_tab)]
        results = {}
        for name, setup, act in scenarios:
            runs = []
            for _ in range(RUNS):
                if setup == "channel":
                    command(f"page {next(fresh_channels)}"); settle(quiet=2)
                else:
                    command("page latest"); settle(quiet=2)
                runs.append(measured(act))
            keys = sorted({key for run in runs for key in run})
            results[name] = {key: statistics.median(run.get(key, 0) for run in runs) for key in keys}
            print(f"{name}: " + " ".join(f"{key}={results[name][key]:g}" for key in keys))
            print("    runs: " + " / ".join(" ".join(f"{key}={run.get(key, 0)}" for key in keys if key in ("FeedPageView", "Sidebar", "Toolbar")) for run in runs))
        if "--json" in sys.argv:
            pathlib.Path(sys.argv[sys.argv.index("--json") + 1]).write_text(json.dumps(results, indent=2) + "\n")
        if "--write" in sys.argv:
            BUDGETS.write_text(json.dumps({name: {view: math.ceil(counts[view] * 1.5) for view in JUDGED if view in counts} for name, counts in results.items()}, indent=2) + "\n")
    finally:
        subprocess.run([*DEV, "stop"])
    sys.exit(0 if judge(results) else 1)


main()
