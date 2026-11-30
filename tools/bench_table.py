"""Turns a lowend_bench.ps1 -Matrix summary into a Markdown table (D-148).

    py tools/bench_table.py SUMMARY.txt
"""
import re
import sys

rows = []
cur = None
for line in open(sys.argv[1], encoding="utf-8-sig"):
    m = re.match(r"== (\S+) (\S+) \(GPU while finishing: ([^)]*)\)", line)
    if m:
        cur = {"preset": m[1], "res": m[2], "gpu": m[3]}
        rows.append(cur)
        continue
    if cur is None:
        continue
    m = re.search(r"mean ([\d.]+) ms \((\d+) fps\), 1% low ([\d.]+) ms \((\d+) fps\)", line)
    if m:
        cur.update(ms=m[1], fps=m[2], low_ms=m[3], low_fps=m[4])
    m = re.search(r"3D drawn at (\S+)", line)
    if m:
        cur["drawn"] = m[1]
    m = re.search(r"working set peak (\d+) MB", line)
    if m:
        cur["ram"] = m[1]
    m = re.search(r"video mem\s+(\d+) MB by Godot's count.*?(\d+) MB by the driver", line)
    if m:
        cur["vram"] = f"{m[1]} / {m[2]}"
print("| Preset | Resolution (3D drawn) | fps | frame time | 1% low | RAM peak | video MB (Godot / driver) |")
print("| --- | --- | --- | --- | --- | --- | --- |")
for r in rows:
    print(f"| {r['preset']} | {r['res']} ({r.get('drawn', '?')}) | {r.get('fps', '?')} | {r.get('ms', '?')} ms | "
          f"{r.get('low_fps', '?')} fps ({r.get('low_ms', '?')} ms) | {r.get('ram', '?')} MB | {r.get('vram', '?')} |")
