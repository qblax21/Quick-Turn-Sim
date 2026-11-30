"""Draws the tyre-log curves (D-145) as one SVG: rear tread surface
temperature, wear and grip against time, for each CSV given.

    py tools/tyre_curves_svg.py OUT.svg LABEL=FILE.csv[:SECONDS] ...
"""
import csv
import sys

W, H, PAD, GAP = 900, 230, 60, 40
COLOURS = ["#d9480f", "#1971c2", "#2f9e44", "#7048e8"]
PANELS = [("surface_c", "rear tread surface, C", 0, 200, 1.0),
          ("wear", "rear wear, %", 0, 10, 100.0),
          ("grip", "rear grip vs new at best temperature", 0.8, 1.0, 1.0)]


def main():
    out = sys.argv[1]
    series = []
    for arg in sys.argv[2:]:
        label, spec = arg.split("=", 1)
        path, _, limit = spec.partition(":")
        rows = list(csv.DictReader(open(path, encoding="utf-8")))
        if limit:
            rows = [r for r in rows if float(r["t_s"]) <= float(limit)]
        series.append((label, rows))
    t_max = max(float(r["t_s"]) for _, rows in series for r in rows)
    height = len(PANELS) * (H + GAP) + 60
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{height}" font-family="sans-serif" font-size="12">',
           f'<rect width="{W}" height="{height}" fill="white"/>']
    for k, (col, title, lo, hi, scale) in enumerate(PANELS):
        top = 20 + k * (H + GAP)
        x0, x1, y0, y1 = PAD, W - 20, top + H, top
        svg.append(f'<text x="{x0}" y="{top - 4}" font-weight="bold">{title}</text>')
        svg.append(f'<rect x="{x0}" y="{y1}" width="{x1 - x0}" height="{H}" fill="none" stroke="#999"/>')
        for i in range(5):
            v = lo + (hi - lo) * i / 4
            y = y0 - (y0 - y1) * i / 4
            svg.append(f'<line x1="{x0}" x2="{x1}" y1="{y:.1f}" y2="{y:.1f}" stroke="#eee"/>')
            svg.append(f'<text x="{x0 - 6}" y="{y + 4:.1f}" text-anchor="end">{v:g}</text>')
        for s, (label, rows) in enumerate(series):
            pts = []
            for r in rows:
                t = float(r["t_s"])
                v = min(max(float(r[col]) * scale, lo), hi)
                pts.append(f"{x0 + (x1 - x0) * t / t_max:.1f},{y0 - (y0 - y1) * (v - lo) / (hi - lo):.1f}")
            svg.append(f'<polyline fill="none" stroke="{COLOURS[s % 4]}" stroke-width="1.5" points="{" ".join(pts)}"/>')
    ly = height - 25
    for s, (label, _) in enumerate(series):
        svg.append(f'<rect x="{PAD + s * 210}" y="{ly - 9}" width="14" height="4" fill="{COLOURS[s % 4]}"/>')
        svg.append(f'<text x="{PAD + s * 210 + 20}" y="{ly}">{label}</text>')
    svg.append(f'<text x="{W - 20}" y="{ly}" text-anchor="end">time, s (0 to {t_max:.0f})</text>')
    svg.append("</svg>")
    open(out, "w", encoding="utf-8").write("\n".join(svg))


main()
