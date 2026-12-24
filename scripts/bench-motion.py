#!/usr/bin/env python3
"""Click-to-motion: seconds from opening a video to its picture moving on the watch page, judged against
docs/performance/motion-budgets.json.

Drives the development app (scripts/yt dev) with `--measure-inline-motion`, which samples the stage's AVPlayerLayer and records
`inline_motion` once the displayed buffer changes with the clock advancing (`first_frame` is isReadyForDisplay). Three cases:
  cached     the stream is in the resolution cache, as look-ahead leaves it (`lookahead ID` first; indexes not read)
  uncached   the warm helper resolves a video this launch hasn't resolved
  hover      the card's muted preview is playing when it's clicked (`hover ID`, then `playhover ID`)
Each case reports the median and p90 of the total and of its phases, which add up to it:
  resolve      click to the stream (zero from the cache)
  prepare      stream to player item: the manifest, and the start rung's and audio's indexes when they aren't cached
  first_frame  item to the layer's first displayable frame: playlists, init and first media segments, decode
  audio        first frame to AVPlayer playing: starting the audio output, about half a second on Bluetooth headphones
  motion       playing to the displayed frame changing: the output's latency, which video waits on to stay in sync
A click that didn't show motion, or a video that never got ready for its case, fails the run: the medians are of the others.
With --verbose each start also prints the player's requests (AVMetrics), from the click.

Needs a development data folder with a Latest feed (see scripts/yt dev), and a session in it for the signed-in starts. It plays real videos (muted) for about a
second each, into a scratch history, with the window ordered in front but never taking focus. Run it alone, with the pointer off
the window: other load moves every number, and a real pointer over the cards ends the harness's hovers.
  scripts/yt bench motion              build, measure, compare with the budgets; exit 1 if any is exceeded
  scripts/yt bench motion --no-build   use the development app already built
  scripts/yt bench motion --runs N     videos per case (default 8; hover uses at most 6, the hover budget per minute)
  scripts/yt bench motion --cases cached,uncached --verbose
  scripts/yt bench motion --app-args=--no-prefetch   extra launch arguments, for same-binary comparisons
                                       (--no-native-premium: signed-in starts the earlier way, cookieless then the
                                        helper's upgrade; --no-native-resolve: the helper only)
"""
import argparse, errno, functools, json, os, pathlib, statistics, subprocess, sys, time

print = functools.partial(print, flush=True)   # progress shows when the output goes to a file

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEV = [str(ROOT / "scripts/yt"), "dev"]
APP = str(ROOT / ".build/FeatherTube Dev.app/Contents/MacOS")   # what `dev` starts and stops
FIFO = ROOT / ".build/dev/fifo"
OUTPUT = ROOT / ".build/dev/fifo.out"
STARTUP = ROOT / ".build/dev-home/Caches/last-startup.json"
SCRATCH = ROOT / ".build/dev/bench-motion-history.sqlite"
SESSION = ROOT / ".build/dev-home/Application Support/Development/youtube-session.cookies.txt"   # looked for, never read
BUDGETS = json.loads((ROOT / "docs/performance/motion-budgets.json").read_text())
PHASES = ("resolve", "prepare", "first_frame", "audio", "motion", "total")
HOVER_CARDS = 10   # candidates for the six hovers: some are stacked under another card, and a private one never previews


class AppDied(Exception):
    """The development app quit (crashed) mid-run: the run has failed."""


def app_running():
    return subprocess.run(["pgrep", "-f", APP], stdout=subprocess.DEVNULL).returncode == 0


def command(line, timeout=5.0):
    """Sends one harness command straight to the pipe and returns its reply, without its half-second pause. Opening a pipe
    nobody reads blocks forever, so it's opened without blocking: no reader within the timeout, or the app gone while waiting
    for the reply, means the app died, and the run stops there."""
    before = OUTPUT.read_text().count("\n") if OUTPUT.exists() else 0
    deadline = time.monotonic() + timeout
    while True:
        try:
            pipe = os.open(FIFO, os.O_WRONLY | os.O_NONBLOCK)
            break
        except OSError as error:   # ENXIO: no reader yet (or any more); ENOENT: no pipe
            if error.errno not in (errno.ENXIO, errno.ENOENT):
                raise
            if not app_running() or time.monotonic() > deadline:
                raise AppDied(f"no reader on the pipe for {line!r}")
            time.sleep(0.05)
    try:
        os.write(pipe, (line + "\n").encode())
    finally:
        os.close(pipe)
    while time.monotonic() < deadline:
        lines = OUTPUT.read_text().splitlines() if OUTPUT.exists() else []
        for reply in lines[before:]:
            if reply.startswith(line + " => "):
                return reply[len(line) + 4:]
        if not app_running():
            raise AppDied(f"quit before answering {line!r}")
        time.sleep(0.01)
    sys.exit(f"No reply to {line!r}")


def wait_for(predicate, seconds, step=0.05):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(step)
    return None


def ids():
    return [entry.split(":") for entry in command("motionids 120").split()]


def start_trace():
    """The start's own trace. Signed in, the Premium upgrade writes one of its own (trigger `upgrade`) about 3 s after a native
    start, over the same file; that one is never the start's."""
    try:
        trace = json.loads(STARTUP.read_text())
    except (OSError, ValueError):
        return None
    return None if trace.get("details", {}).get("trigger") == "upgrade" else trace


def finished_trace():
    trace = start_trace()
    if not trace:
        return None
    stages = trace.get("seconds_from_click", {})
    return trace if "inline_motion" in stages or "inline_motion_unobserved" in stages else None


def phases(stages):
    first, playing = stages["first_frame"], stages.get("playing", stages["first_frame"])
    return {"resolve": stages["resolved"], "prepare": stages["prepared"] - stages["resolved"],
            "first_frame": first - stages["prepared"], "audio": max(0.0, playing - first),
            "motion": stages["inline_motion"] - max(first, playing), "total": stages["inline_motion"]}


def visible():
    """The window in front of the others (it can't take a Space someone has moved to): only a visible stage draws frames.
    `mini front` answers `occlusion=true` when the window is visible (its occlusion state contains .visible)."""
    return wait_for(lambda: "occlusion=true" in command("mini front"), 60, step=1)


def measure(open_line, verbose):
    if not visible():
        print(f"  {open_line.split()[-1]}: skipped, the window was covered for a minute")
        return None
    if not open_line.startswith("playhover"):
        park_pointer()   # a pointer resting on a card would hover it: a resolve and a preview during the measurement
    STARTUP.unlink(missing_ok=True)
    reply = command(open_line)
    trace = wait_for(finished_trace, 12)
    time.sleep(0.2)   # the player's last requests reach the trace a moment after it reports motion
    trace = (start_trace() or trace) if trace else None
    command("stop")
    time.sleep(1.0)   # let the old item's teardown and any late network finish before the next click
    video = open_line.split()[-1]
    if not trace:
        print(f"  {video}: no motion within 12 s ({reply})")
        return None
    stages, details = trace["seconds_from_click"], trace["details"]
    if "inline_motion" not in stages or "first_frame" not in stages:
        print(f"  {video}: motion not observed ({details.get('inline_motion_unobserved_reason')})")
        return None
    result = phases(stages)
    print(f"  {video}: total {result['total']:.3f} s  " + "  ".join(f"{k} {v:.3f}" for k, v in result.items() if k != "total")
          + f"  [{details.get('resolution')}, {resolved_by(details)}, index {details.get('index_at_resolution')}, {trace['resolved_media'].get('height')}p, "
          + f"{trace['resolved_media'].get('video_format')}+{trace['resolved_media'].get('audio_format')}]")
    if verbose:
        for line in details.get("requests", []) + details.get("events", []):
            print("      " + line)
    result["formats"] = f"{trace['resolved_media'].get('video_format')}+{trace['resolved_media'].get('audio_format')}"
    return result


def resolved_by(details):
    """native (this process's player request), helper, or a native miss and why, then helper."""
    timing = details.get("resolver_timing") or {}
    if timing.get("native_premium") == 1:   # the account's answer from the app (PlayerSource)
        return (f"native premium {timing.get('np_seconds', 0):.3f} (player {timing.get('np_player_seconds', 0):.3f}, "
                f"solve {timing.get('np_solve_seconds', 0):.3f})")
    premium_miss = [key[len("native_premium_miss_"):] for key in timing if key.startswith("native_premium_miss_")]
    prefix = f"native premium miss ({','.join(premium_miss)}), " if premium_miss else ""
    if "native" not in timing:
        if prefix:
            return prefix + "helper"
        return "cache" if details.get("resolution") == "cache" else "helper"
    if timing["native"] == 1:
        return prefix + f"native {timing.get('native_seconds', 0):.3f}"
    reasons = [key[len("native_miss_"):] for key in timing if key.startswith("native_miss_")]
    return prefix + "native miss (" + ",".join(reasons) + "), helper"


def p90(values):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, round(0.9 * (len(ordered) - 1)))]


def summarize(samples):
    """`samples`: one for each start asked for, None for one that didn't work."""
    asked, samples = len(samples), [sample for sample in samples if sample]
    rows = {name: {"median": statistics.median(s[name] for s in samples), "p90": p90([s[name] for s in samples]), "n": len(samples), "asked": asked}
            for name in PHASES} if samples else {"total": {"n": 0, "asked": asked}}
    if samples:
        formats = {}
        for sample in samples:
            formats[sample.get("formats")] = formats.get(sample.get("formats"), 0) + 1
        rows["formats"] = formats
    return rows


def verdict(case, rows, budget):
    """Whether a case is within its budget, every start of it having worked, and says so."""
    total = rows["total"]
    whole = total["n"] > 0 and total["n"] == total["asked"]
    if not whole:
        print(f"{case}: {total['n']} of {total['asked']} starts worked  FAILED")
    within = [total.get(stat) is not None and total[stat] <= limit for stat, limit in budget.items()]
    for (stat, limit), ok in zip(budget.items(), within):
        value = total.get(stat)
        print(f"{case} {stat}: {'missing' if value is None else f'{value:.3f}'} s (budget {limit}) {'ok' if ok else 'OVER'}")
    return whole and all(within) and bool(budget)


def park_pointer():
    """The real pointer to the right of the window: resting on a card, it hovers that card, which ends the harness's hover
    (one preview at a time). `warp X Y` is in window points from its top left; the window is 1440 wide (`dev start`)."""
    command("warp 1500 400")


def run_hover(count, top, verbose):
    command("frontmost on")
    samples = []
    for video in top:
        if len(samples) >= count:
            break
        park_pointer()
        command(f"hover {video}")
        if not visible():
            samples.append(None)
            continue
        # A video stacked under its channel's newest card has no card of its own to hover.
        if not wait_for(lambda: video in command("cardframe"), 1):
            command(f"hoverend {video}")
            print(f"  {video}: no card of its own on the page (stacked), skipped")
            continue
        shown = wait_for(lambda: (lambda state: "shown=true" in state and "rate=1.0" in state)(command("previewstate")), 8)
        if not shown:
            command(f"hoverend {video}")
            print(f"  {video}: the preview never played")
            samples.append(None)
            continue
        time.sleep(0.4)   # a person's click lands a moment after the preview starts moving
        samples.append(measure(f"playhover {video}", verbose))
        command(f"hoverend {video}")
    command("frontmost off")
    return samples


def run_cached(count, fresh, verbose):
    picked = fresh[:count]
    # One at a time: prefetch runs at most two resolves at once and drops a look-ahead that finds no room.
    for video in picked:
        command(f"lookahead {video}")
        wait_for(lambda: dict(ids()).get(video) == "c", 20, step=0.3)
    samples = []
    for video in picked:
        ready = dict(ids()).get(video) == "c"
        if not ready:
            print(f"  {video}: never got into the cache")
        samples.append(measure(f"playcard {video}", verbose) if ready else None)
    return samples


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--runs", type=int, default=8)
    parser.add_argument("--cases", default="hover,uncached,cached")
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--app-args", default="")
    args = parser.parse_args()
    cases = args.cases.split(",")
    if not args.no_build:
        subprocess.run([*DEV, "build", "release"], check=True)
    for suffix in ("", "-wal", "-shm"): pathlib.Path(f"{SCRATCH}{suffix}").unlink(missing_ok=True)
    # With no session its window would be the sign-in.
    account = [] if SESSION.exists() else ["--sample-account"]
    subprocess.run([*DEV, "start", *account, "--measure-inline-motion", f"--playback-file={SCRATCH}", *args.app_args.split()],
                   check=True, stdout=subprocess.DEVNULL)
    results = {}
    try:
        command("page latest"); command("mini front")
        # The feed loads and the warm helper starts at launch; nothing is measured until both have settled.
        if not wait_for(lambda: len(ids()) >= 2 * args.runs + HOVER_CARDS + 1, 60, step=1):
            sys.exit(f"Latest has too few playable videos: {len(ids())}")
        time.sleep(8)
        listed = ids()
        top = [video for video, _ in listed[:HOVER_CARDS]]
        fresh = [video for video, state in listed[HOVER_CARDS:] if state == "u"]
        # One open first: the first player, decoder and manifest server of a launch cost extra once.
        measure(f"playcard {fresh.pop()}", False)
        # Hover first: it's the case that needs the hover budget (six resolves a minute), which nothing else here touches.
        if "hover" in cases:
            print("hover (the card's preview playing at the click)")
            results["hover"] = summarize(run_hover(min(args.runs, 6), top, args.verbose))
        if "uncached" in cases:
            print("uncached (warm helper, never resolved this launch)")
            results["uncached"] = summarize([measure(f"playcard {video}", args.verbose) for video in fresh[:args.runs]])
            fresh = fresh[args.runs:]
        if "cached" in cases:
            print("cached (stream resolved ahead, as look-ahead does)")
            results["cached"] = summarize(run_cached(args.runs, fresh, args.verbose))
    except AppDied as died:
        reports = sorted(pathlib.Path.home().glob("Library/Logs/DiagnosticReports/FeatherTube-*.ips"), key=lambda p: p.stat().st_mtime)
        print(f"\nFAILED: the development app died mid-run ({died})."
              + (f" Newest crash report: {reports[-1]}" if reports and time.time() - reports[-1].stat().st_mtime < 120 else ""))
        sys.exit(1)
    finally:
        subprocess.run([*DEV, "stop"])
    print("\nmedian / p90 in seconds")
    print(f"{'':10}" + "".join(f"{name:>15}" for name in PHASES))
    for case, rows in results.items():
        print(f"{case:10}" + "".join(f"{rows[name]['median']:>7.3f} /{rows[name]['p90']:>6.3f}" for name in PHASES) + f"   n={rows['total']['n']}" if "formats" in rows else f"{case:10} no samples")
        if "formats" in rows:
            print(f"{'':10}formats at the first frame: " + ", ".join(f"{name} x{count}" for name, count in sorted(rows["formats"].items(), key=lambda item: -item[1])))
    passed = [verdict(case, rows, BUDGETS.get(case, {})) for case, rows in results.items()]
    (ROOT / ".build/dev/motion-latest.json").write_text(json.dumps(results, indent=2))
    sys.exit(0 if passed and all(passed) else 1)


main()
