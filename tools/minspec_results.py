#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Reads a minimum-spec bench results zip (D-203) and prints what it
measured, and the store-page lines it supports.

    py tools/minspec_results.py QTS_minspec_results_<date>.zip [more.zip]
    py tools/minspec_results.py --self-test

Only measured figures go into the proposed lines: the PC's own CPU, GPU and
RAM, and the preset that held the frame rate on it. It writes nothing;
store/system_requirements.md and docs/STORE_PAGE.md are edited by hand
from its output, each line marked measured with the PC it came from.

A preset "holds 60" on a run when its 1 % low is at least 55 fps, and is
"playable" when its 1 % low is at least 30 fps and its mean at least 45.
"""

import re
import sys
import zipfile

HOLD_60 = 55.0
PLAYABLE_LOW = 30.0
PLAYABLE_MEAN = 45.0


def parse_run(text):
    r = {}
    m = re.search(r"^GPU\s+(.+)$", text, re.M)
    r["gpu"] = m.group(1).strip() if m else "?"
    m = re.search(r"^API\s+(\S+)", text, re.M)
    r["api"] = m.group(1) if m else "?"
    m = re.search(r"^run\s+the computer drives (\S+)", text, re.M)
    r["track"] = m.group(1) if m else "?"
    m = re.search(r"^\[(.+)\]$", text, re.M)
    r["preset"] = m.group(1) if m else "?"
    m = re.search(r"^window\s+(\d+x\d+), 3D drawn at (\d+x\d+)", text, re.M)
    r["window"], r["drawn"] = (m.group(1), m.group(2)) if m else ("?", "?")
    m = re.search(r"^frame time\s+mean ([\d.]+) ms \((\d+) fps\), 1% low ([\d.]+) ms \((\d+) fps\), worst ([\d.]+) ms", text, re.M)
    if not m:
        return None
    r["mean_ms"], r["fps"], r["low_ms"], r["low_fps"], r["worst_ms"] = (
        float(m.group(1)), float(m.group(2)), float(m.group(3)), float(m.group(4)), float(m.group(5)))
    m = re.search(r"^GPU time\s+mean ([\d.]+) ms per frame, busy (\d+)%", text, re.M)
    r["gpu_ms"], r["gpu_busy"] = (float(m.group(1)), int(m.group(2))) if m else (None, None)
    m = re.search(r"^physics\s+tick mean (\d+) us, worst (\d+) us", text, re.M)
    r["tick_us"], r["tick_worst_us"] = (int(m.group(1)), int(m.group(2))) if m else (None, None)
    m = re.search(r"^RAM\s+working set peak (\d+) MB", text, re.M)
    r["ram_mb"] = int(m.group(1)) if m else None
    m = re.search(r"^video mem\s+.*?(\d+) MB by the driver", text, re.M)
    r["vram_mb"] = int(m.group(1)) if m else None
    m = re.search(r"^hitches\s+(\d+)", text, re.M)
    r["hitches"] = int(m.group(1)) if m else None
    return r


def verdict(r):
    if r["low_fps"] >= HOLD_60:
        return "holds 60"
    if r["low_fps"] >= PLAYABLE_LOW and r["fps"] >= PLAYABLE_MEAN:
        return "playable"
    return "too slow"


def read_zip(path):
    with zipfile.ZipFile(path) as z:
        names = z.namelist()
        system = z.read("system.txt").decode("utf-8-sig") if "system.txt" in names else ""
        runs_txt = z.read("runs.txt").decode("utf-8-sig") if "runs.txt" in names else ""
        runs = []
        for n in sorted(names):
            if n.startswith("run") and n.endswith(".txt") and n != "runs.txt":
                r = parse_run(z.read(n).decode("utf-8-sig"))
                if r:
                    runs.append(r)
    return system, runs_txt, runs


def field(system, name):
    out = [ln[14:].strip() for ln in system.splitlines() if ln.startswith(name.ljust(14))]
    return out


def report(path):
    system, runs_txt, runs = read_zip(path)
    print(f"## {path}\n")
    print("```")
    print(system.strip())
    print("```\n")
    failed = [ln for ln in runs_txt.splitlines() if "FAILED" in ln]
    print("| Run | API | Track | 3D drawn | Mean fps | 1% low fps | Worst ms | GPU busy | Physics tick (worst) | RAM MB | Video MB | Verdict |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for r in runs:
        print(f"| {r['preset']} | {r['api']} | {r['track']} | {r['drawn']} | {r['fps']:.0f} | {r['low_fps']:.0f} | {r['worst_ms']:.1f} | "
              f"{r['gpu_busy']}% | {r['tick_us']} us ({r['tick_worst_us']}) | {r['ram_mb']} | {r['vram_mb']} | {verdict(r)} |")
    for ln in failed:
        print(f"\nFailed: {ln}")
    print()
    if any("ON BATTERY" in ln for ln in system.splitlines()):
        print("**The laptop was on battery: the figures may be low. Not used for the store page.**\n")
        return
    # The lowest preset that is playable and the one that holds 60.
    order = {"Very Low": 0, "Low": 1, "Medium": 2, "High": 3}
    by_preset = {}
    for r in runs:
        by_preset.setdefault(r["preset"], []).append(r)
    playable = [p for p in sorted(by_preset, key=lambda p: order.get(p, 9))
                if all(verdict(r) != "too slow" for r in by_preset[p])]
    holds = [p for p in playable if all(verdict(r) == "holds 60" for r in by_preset[p])]
    cpu = "; ".join(field(system, "CPU")) or "?"
    gpus = [g for g in field(system, "GPU") if "Virtual" not in g and "Basic" not in g]
    ram = "; ".join(field(system, "RAM")) or "?"
    peak = max((r["ram_mb"] or 0) for r in runs) if runs else 0
    print("What this PC shows (measured; a minimum line may name this PC's parts only if it is a low-end PC):\n")
    if not playable:
        print("- Nothing was playable on this PC: it is below the minimum. The minimum is at least this PC's level.")
        return
    best = playable[0]
    rs = by_preset[best]
    lows = ", ".join(f"{r['track']} {r['fps']:.0f} fps (1% low {r['low_fps']:.0f})" for r in rs)
    print(f"- Graphics: {gpus[0] if gpus else '?'} **[measured]**: lowest playable preset {best}, 3D at {rs[0]['drawn']}: {lows}.")
    print(f"- Processor: {cpu} **[measured]**: physics tick worst {max(r['tick_worst_us'] or 0 for r in rs)} us of 1000.")
    print(f"- Memory: this PC has {ram}; the game peaked at {peak} MB **[measured]**.")
    if holds:
        print(f"- Holds 60 fps at: {', '.join(holds)} **[measured]**.")
    print()


def self_test():
    sample = """Quick Turn Sim render bench, version 0.1.0
GPU         Intel(R) UHD Graphics 620 (Intel)
API         opengl3 3.3.0
run         the computer drives Harrow in the Kestrel RC from a standing start; frames from 5 s in

[Very Low]
window      1280x720, 3D drawn at 1280x720 (render scale 1.00), smoke 1
frames      2400 over 60 s, lap not finished
frame time  mean 22.10 ms (45 fps), 1% low 31.00 ms (32 fps), worst 40.00 ms
GPU time    mean 20.00 ms per frame, busy 90% of the time
physics     tick mean 150 us, worst 600 us (budget 1000 us)
hitches     0 over 50 ms
RAM       working set peak 420 MB, 400 MB at the end; Godot's own allocations peak 0 MB
video mem   55 MB by Godot's count (textures 36, buffers 19), 97 MB by the driver's
"""
    r = parse_run(sample)
    assert r["preset"] == "Very Low" and r["api"] == "opengl3", r
    assert r["fps"] == 45 and r["low_fps"] == 32 and r["vram_mb"] == 97 and r["ram_mb"] == 420, r
    assert verdict(r) == "playable"
    assert verdict(dict(r, low_fps=56)) == "holds 60"
    assert verdict(dict(r, low_fps=25)) == "too slow"
    assert parse_run("nothing") is None
    print("minspec_results: self-test PASS")


def main(argv):
    if argv == ["--self-test"]:
        self_test()
        return 0
    if not argv:
        print(__doc__)
        return 2
    for p in argv:
        report(p)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
