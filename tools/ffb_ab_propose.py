#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Proposes force-feedback preset values from blind A/B test logs (D-201).

    py tools/ffb_ab_propose.py <ab_*.csv> [more.csv ...]
    py tools/ffb_ab_propose.py --self-test

Reads the CSV files the in-game A/B test writes (user://ffb_ab/, that is
%APPDATA%/Godot/app_userdata/sim-frontend/ffb_ab/ for a repository run, or
%APPDATA%/Quick Turn Sim/ffb_ab/ for the packaged game) and prints, per
parameter, what was picked and a proposed value, as TOML lines to paste into
the preset. It changes no file: a proposal is reviewed, then written by hand.

Rules, in order:
- A setting that clipped more than 2 % of its run (D-189's line) is not
  proposed, however often it was picked.
- A variant is proposed when it was picked over the preset as written more
  often than not and at least twice (ties, "no difference" and a single
  pick keep the preset's value).
- Gain has two variants (up and down); if both are preferred to the preset,
  which contradicts itself, the preset's gain stays.
Picks are one driver's on one day: run the test at least twice, on
different days, and pass all the files.
"""

import csv
import sys
from collections import defaultdict

CLIP_LIMIT = 2.0


def read(paths):
    rows = []
    preset = None
    for path in paths:
        with open(path, newline="", encoding="utf-8") as f:
            lines = [ln for ln in f if not ln.startswith("#")]
        for r in csv.DictReader(lines):
            rows.append(r)
        name = path.replace("\\", "/").rsplit("/", 1)[-1]
        if name.startswith("ab_"):
            p = name[3:].rsplit("_", 2)[0]
            if preset and p != preset:
                raise SystemExit(f"files from different presets: {preset} and {p}")
            preset = p
    return preset, rows


def propose(rows):
    """Returns {param: (proposed value or None, reason)} and per-change tallies."""
    tally = defaultdict(lambda: {"variant": 0, "base": 0, "same": 0, "clip_v": [], "clip_b": [], "base_v": None, "variant_v": None})
    for r in rows:
        key = (r["param"], r["change"])
        t = tally[key]
        t[r["pick"]] += 1
        t["clip_v"].append(float(r["clip_variant_pct"]))
        t["clip_b"].append(float(r["clip_base_pct"]))
        t["base_v"] = float(r["base"])
        t["variant_v"] = float(r["variant"])
    out = {}
    by_param = defaultdict(list)
    for (param, change), t in tally.items():
        by_param[param].append((change, t))
    for param, changes in sorted(by_param.items()):
        winners = []
        notes = []
        for change, t in changes:
            clip_v = max(t["clip_v"])
            line = f"{change}: variant {t['variant']}, as written {t['base']}, no difference {t['same']}; clipped up to {clip_v:.1f} % changed, {max(t['clip_b']):.1f} % as written"
            if clip_v > CLIP_LIMIT:
                line += " (changed setting clips over 2 %: not proposed)"
            elif t["variant"] > t["base"] and t["variant"] >= 2:
                winners.append((change, t))
            elif t["variant"] > t["base"]:
                line += " (one pick only: run the test again)"
            notes.append(line)
        base_v = changes[0][1]["base_v"]
        if len(winners) == 1:
            value = winners[0][1]["variant_v"]
            reason = f"changed setting {winners[0][0]} preferred"
        elif len(winners) > 1:
            value, reason = None, "both directions preferred: contradictory, keep the preset's value"
        else:
            value, reason = None, "preset as written preferred or no clear preference"
        out[param] = (value, base_v, reason, notes)
    return out


def report(preset, result):
    print(f"# Proposed changes to {preset or 'the preset'} (D-201 A/B test); review before writing them")
    changed = 0
    for param, (value, base_v, reason, notes) in result.items():
        for n in notes:
            print(f"#   {param} {n}")
        if value is None:
            print(f"# {param}: keep {base_v:g} ({reason})")
        else:
            changed += 1
            print(f'{param} = {{ value = {value:g}, source = "D-201 blind A/B test: {reason}; was {base_v:g}", confidence = "tested by one driver" }}')
    if changed == 0:
        print("# Nothing to change: keep the preset as it is.")


def self_test():
    rows = [
        # gain up preferred twice, clean clipping: proposed.
        {"param": "gain", "change": "x1.2", "base": "0.26", "variant": "0.312", "pick": "variant", "clip_base_pct": "0.4", "clip_variant_pct": "1.1"},
        {"param": "gain", "change": "x1.2", "base": "0.26", "variant": "0.312", "pick": "variant", "clip_base_pct": "0.3", "clip_variant_pct": "1.4"},
        {"param": "gain", "change": "x0.8", "base": "0.26", "variant": "0.208", "pick": "base", "clip_base_pct": "0.4", "clip_variant_pct": "0.1"},
        # road feel preferred but clips: refused.
        {"param": "road_feel", "change": "=1.5", "base": "1", "variant": "1.5", "pick": "variant", "clip_base_pct": "0.5", "clip_variant_pct": "2.6"},
        # damping: no difference: kept.
        {"param": "damping_nm_s_per_rad", "change": "=0.08", "base": "0.03", "variant": "0.08", "pick": "same", "clip_base_pct": "0.5", "clip_variant_pct": "0.5"},
    ]
    r = propose(rows)
    assert abs(r["gain"][0] - 0.312) < 1e-9, r["gain"]
    assert r["road_feel"][0] is None, r["road_feel"]
    assert r["damping_nm_s_per_rad"][0] is None
    # Both gain directions preferred: contradictory, kept.
    rows2 = rows[:2] + [dict(rows[2], pick="variant"), dict(rows[2], pick="variant")]
    assert propose(rows2)["gain"][0] is None
    # A single pick proposes nothing.
    assert propose(rows[:1] + rows[2:])["gain"][0] is None
    print("ffb_ab_propose: self-test PASS")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if not argv:
        print(__doc__)
        return 2
    preset, rows = read(argv)
    if not rows:
        print("no trials in the file(s)")
        return 1
    report(preset, propose(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
