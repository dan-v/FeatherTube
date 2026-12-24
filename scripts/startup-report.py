#!/usr/bin/env python3
"""Summarize local video starts, keeping user opens separate from recovery and other triggers."""

import argparse
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--scripted", action="store_true", help="Read scripted runs")
triggers = parser.add_mutually_exclusive_group()
triggers.add_argument("--all-triggers", action="store_true", help="Include non-user triggers")
triggers.add_argument("--trigger", help="Show one trigger, such as queue or user")
parser.add_argument("--log", type=Path, help="Read this JSONL file, such as an isolated development log")
parser.add_argument("--extraction-traced", action="store_true", help="Only include starts with measured helper extraction")
args = parser.parse_args()

name = "startup-log-scripted.jsonl" if args.scripted else "startup-log.jsonl"
path = args.log or Path.home() / "Library/Caches/FeatherTube" / name
if not path.exists():
    parser.exit(1, f"No log yet at {path}\n")

rows = [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
selected_trigger = args.trigger
if selected_trigger is None and not args.all_triggers and not args.scripted:
    selected_trigger = "user"
if selected_trigger is not None:
    rows = [row for row in rows if row.get("trigger", "user") == selected_trigger]
if args.extraction_traced:
    rows = [row for row in rows if "extraction_wall_seconds" in row.get("resolver_timing", {})]
    if not rows:
        parser.exit(1, "No extraction-traced starts match these filters. Capture a new run with --trace-resolver-requests.\n")


groups = defaultdict(list)
for row in rows:
    stages = row.get("stages", {})
    if row.get("pip"):
        surface = "PiP"
    elif "item_ready_without_surface" in stages:
        surface = "without surface"
    else:
        surface = "inline/unknown"
    path_label = row.get("path") or "unknown path"
    groups[row.get("trigger", "user"), surface, path_label, row.get("resolution", "unknown"),
           row.get("timing_origin", "legacy"), row.get("index_at_resolution", "unknown"),
           row.get("reuse_failed") is True, "hover_preview_position" in row,
           "untracked" if "feed_hover_seconds" not in row else
           "none observed" if row["feed_hover_seconds"] == 0 else
           # The resolve starts at 150 ms of rest and the preview at 450 ms.
           "under 150 ms" if row["feed_hover_seconds"] < 0.150 else
           "150-450 ms" if row["feed_hover_seconds"] < 0.450 else "450 ms or more"].append(row)

# How the account's Premium path did, first: it falls back without a word, so this is where a break shows. `resolver_timing` is only on
# starts the click resolved itself; the formats are on every start since December 2026 (721 is 1080p Premium, 141 and 258 its audio).
timed = [row["resolver_timing"] for row in rows if row.get("resolver_timing")]
misses = Counter(key.removeprefix("native_premium_").replace("_", " ") for timing in timed for key, value in timing.items()
                 if value == 1 and key.startswith(("native_premium_miss_", "native_premium_off_")))
if timed:
    served = sum(timing.get("native_premium") == 1 for timing in timed)
    print(f"Account's own answer in-process: {served} of {len(timed)} uncached starts" + (f" ({', '.join(f'{why}: {count}' for why, count in misses.most_common())})" if misses else ""))
recoveries = Counter(row.get("recovery_reason", "reason not recorded") for row in rows if row.get("trigger") == "network_recovery")
if recoveries:
    print(f"{sum(recoveries.values())} network recoveries: " + ", ".join(f"{why} ({count})" for why, count in recoveries.most_common()))
formats = Counter(row["formats"] for row in rows if row.get("formats"))
if formats:
    print("Formats played: " + ", ".join(f"{name}: {count}" for name, count in formats.most_common(8)))
failures = [row for row in rows if row.get("outcome") == "failed"]
if failures:
    reasons = Counter(row.get("failure", "reason not recorded") for row in failures)
    print(f"{len(failures)} failed: " + "; ".join(f"{why} ({count})" for why, count in reasons.most_common()))
print(f"{len(rows)} starts. Stage times are median / p95 (number of samples).")
for (trigger, surface, path, source, origin, index_state, retried_reuse, from_hover, hover_dwell), attempts in sorted(groups.items()):
    played = [row for row in attempts if row.get("outcome") == "played"]
    failed = sum(row.get("outcome") == "failed" for row in attempts)
    abandoned = sum(row.get("outcome") == "abandoned" for row in attempts)
    retry_label = ", reused stream retried" if retried_reuse else ""
    hover_label = ", hover handoff" if from_hover else ""
    dwell_label = "" if hover_dwell == "untracked" else f", feed hover {hover_dwell}"
    print(f"  {trigger}, {surface}, {path}, {source}, {origin}, indexes {index_state}{retry_label}{hover_label}{dwell_label} — {len(played)} played, {failed} failed, {abandoned} abandoned")
    unobserved = Counter(
        row.get("inline_motion_unobserved_reason", "unknown")
        for row in played if "inline_motion_unobserved" in row.get("stages", {})
    )
    if unobserved:
        reasons = ", ".join(f"{reason.replace('_', ' ')}: {count}" for reason, count in sorted(unobserved.items()))
        print(f"    inline motion unobserved in {sum(unobserved.values())} played starts ({reasons})")
    no_surface = sum(
        row.get("inline_motion_requested") and
        "item_ready_without_surface" in row.get("stages", {}) and
        "inline_motion" not in row.get("stages", {})
        for row in played if row.get("inline_motion_requested")
    )
    if no_surface:
        print(f"    motion sampling requested but no visible surface in {no_surface} played starts")
    retry_durations = sorted(
        row["stages"]["reuse_retry_resolved"] - row["stages"]["reuse_retry_started"]
        for row in attempts
        if {"reuse_retry_started", "reuse_retry_resolved"} <= row.get("stages", {}).keys()
    )
    if retry_durations:
        p95 = retry_durations[math.ceil(0.95 * len(retry_durations)) - 1]
        print(f"    {'reuse retry resolve':27} {median(retry_durations):.3f}s / {p95:.3f}s ({len(retry_durations)})")
    for start, end, label in (
        ("task_started", "resolved", "task to resolve"),
        ("resolved", "prepared", "resolve to prepared"),
        ("prepared", "first_frame", "prepared to first frame"),
        ("first_frame", "stage_uncovered", "first frame to stage"),
        ("stage_uncovered", "inline_buffer_sampled", "stage to buffer sample"),
        ("inline_buffer_sampled", "inline_motion", "buffer sample to motion"),
    ):
        intervals = sorted(
            stages[end] - stages[start]
            for row in played
            if {start, end} <= (stages := row.get("stages", {})).keys()
            and stages[end] >= stages[start]
        )
        if intervals:
            p95 = intervals[math.ceil(0.95 * len(intervals)) - 1]
            print(f"    {label:27} {median(intervals):.3f}s / {p95:.3f}s ({len(intervals)})")
    press_leads = sorted(row["press_preparation_lead_seconds"] for row in played if "press_preparation_lead_seconds" in row)
    if press_leads:
        p95 = press_leads[math.ceil(0.95 * len(press_leads)) - 1]
        print(f"    {'press preparation lead':27} {median(press_leads):.3f}s / {p95:.3f}s ({len(press_leads)}/{len(played)} played)")
    request_keys = [
        f"{phase}_{metric}"
        for phase in ("player_api", "player_script", "watch_page", "other")
        for metric in ("requests", "open_seconds", "read_seconds")
    ]
    measured_network = []
    residuals = []
    outside_extraction = []
    for row in played:
        timing = row.get("resolver_timing", {})
        wall = timing.get("helper_seconds")
        extraction = timing.get("extraction_wall_seconds")
        if wall is not None and extraction is not None and 0 <= extraction <= wall:
            outside_extraction.append(wall - extraction)
        if wall is None or not any(key in timing for key in request_keys if key.endswith("_requests")):
            continue
        network = sum(timing.get(key, 0) for key in request_keys if not key.endswith("_requests"))
        if 0 <= network <= wall:
            measured_network.append(network)
            residuals.append(wall - network)
    for label, intervals in (
        ("traced request open + read", measured_network),
        ("remaining helper wall time", residuals),
        ("wall outside extraction", outside_extraction),
    ):
        if intervals:
            intervals.sort()
            p95 = intervals[math.ceil(0.95 * len(intervals)) - 1]
            print(f"    {label:27} {median(intervals):.3f}s / {p95:.3f}s ({len(intervals)})")
    for field, keys in (
        ("stages", ("resolved", "prepared", "first_frame", "stage_uncovered", "inline_buffer_sampled", "inline_motion", "item_ready_without_surface", "playing")),
        ("resolver_timing", ("browser_snapshot_seconds", "helper_spawn_seconds", "helper_seconds", "decode_seconds", "helper_attempts", "extraction_wall_seconds", "extraction_cpu_seconds", *request_keys)),
    ):
        for key in keys:
            times = sorted(row[field][key] for row in played if key in row.get(field, {}))
            if times:
                p95 = times[math.ceil(0.95 * len(times)) - 1]
                unit = "" if key == "helper_attempts" or key.endswith("_requests") else "s"
                print(f"    {key:27} {median(times):.3f}{unit} / {p95:.3f}{unit} ({len(times)})")
