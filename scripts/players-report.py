#!/usr/bin/env python3
"""The last `scripts/yt bench players` as a Markdown table: the median of its rounds, with the lowest and highest where they differ.

  python3 scripts/players-report.py [RESULTS.json]
"""
import json, pathlib, statistics, sys

NAMES = {"lite": "FeatherTube", "brave": "Brave", "chrome": "Chrome", "chrome-h264": "Chrome, H.264", "safari": "Safari", "firefox": "Firefox", "freetube": "FreeTube"}


def above(round_, part, read):
    """What the Mac used with this player beyond what it used just before it: with whatever macOS does for the player counted too."""
    if part not in round_ or "before" not in round_:
        return None
    now, before = read(round_[part]), read(round_["before"])
    return None if now is None or before is None else now - before


ROWS = [("Start the player and see the video", "s", 1, lambda r: r.get("cold_s")),
        ("Open another video by its address", "s", 1, lambda r: r.get("warm_s")),
        ("Click a video in a loaded page", "s", 1, lambda r: r.get("click_s")),
        ("Memory while playing", "MB", 0, lambda r: r.get("play", {}).get("memory_mb")),
        ("CPU while playing, % of one core", "", 0, lambda r: r.get("play", {}).get("cpu_pct")),
        ("CPU power while playing", "mW", 0, lambda r: r["play"]["cpu_w"] * 1000 if "play" in r else None),
        ("CPU paused, % of one core", "", 1, lambda r: r.get("paused", {}).get("cpu_pct")),
        ("The whole Mac's power while playing", "W", 1, lambda r: r.get("play", {}).get("mac_w")),
        ("The whole Mac's power above idle, playing", "W", 1, lambda r: above(r, "play", lambda m: m.get("sensor_w"))),
        ("The whole Mac's CPU above idle, playing", "", 0, lambda r: above(r, "play", lambda m: m["elsewhere_pct"] + m["cpu_pct"])),
        ("The whole Mac's power above idle, paused", "W", 1, lambda r: above(r, "paused", lambda m: m.get("sensor_w"))),
        ("Frames dropped", "", 0, lambda r: r.get("play", {}).get("dropped")),
        ("Processes", "", 0, lambda r: r.get("play", {}).get("processes"))]


def cell(values, unit, digits):
    if not values:
        return "–"
    low, middle, high = (f"{value:,.{digits}f}" for value in (min(values), statistics.median(values), max(values)))
    return f"{middle}{' ' + unit if unit else ''}" + (f" ({low}–{high})" if low != high else "")


def main():
    root = pathlib.Path(__file__).resolve().parent.parent
    told = json.loads(pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else root / ".build/players/results.json").read_text())
    players = sorted(told["players"], key=lambda name: list(NAMES).index(name))
    print(f"{told['at']}, {told['mac']}, macOS {told['macos']}, {max(len(told['players'][name]['rounds']) for name in players)} rounds.\n")
    print("| | " + " | ".join(NAMES[name] for name in players) + " |\n|---|" + "---:|" * len(players))
    for title, unit, digits, read in ROWS:
        found = {name: [value for each in told["players"][name]["rounds"] if (value := read(each)) is not None] for name in players}
        if any(found.values()):
            print(f"| {title} | " + " | ".join(cell(found[name], unit, digits) for name in players) + " |")
    print("| Size on disk | " + " | ".join(f"{told['players'][name]['size_mb']:,.0f} MB" for name in players) + " |")
    print("| Version | " + " | ".join(told["players"][name]["version"] for name in players) + " |")
    pictures = {name: sorted({f"{r['play'].get('width')}×{r['play'].get('height')} {r['play'].get('codecs') or ''}".strip() for r in told["players"][name]["rounds"] if "play" in r}) for name in players}
    print("\nWhat played: " + "; ".join(f"{NAMES[name]} {', '.join(found)}" for name, found in pictures.items()) + ".")
    for name in players:
        for number, each in enumerate(told["players"][name]["rounds"], 1):
            for problem in each.get("problems", []):
                print(f"- Round {number}, {NAMES[name]}: {problem}")
            busy = max((each[part].get("elsewhere_pct", 0) for part in ("play", "paused") if part in each), default=0)
            if busy > 100:
                print(f"- Round {number}, {NAMES[name]}: something else used {busy:.0f}% of a core meanwhile.")


main()
