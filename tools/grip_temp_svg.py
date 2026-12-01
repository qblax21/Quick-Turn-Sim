"""Draws tyre grip against grip temperature (D-150) as one SVG: the model
before and after the overheating fade, the published drift fit it takes its
slope from, and the samples of tyre-log CSVs (one dot a second).

    py tools/grip_temp_svg.py OUT.svg LABEL=FILE.csv ...

The grip temperature is the model's: 0.6 tread surface plus 0.4 core. Wear
is divided out of the logged grip (8 % loss at full wear), so the dots sit
on the temperature curve.
"""
import csv
import math
import sys

W, H, L, R, T, B = 900, 520, 70, 30, 40, 60
T_LO, T_HI, G_LO, G_HI = 0.0, 200.0, 0.5, 1.02
COLOURS = ["#d9480f", "#1971c2", "#2f9e44", "#7048e8"]
# Model values from data/tires/summer_205_55r16.toml (every tyre file shares them).
OPT, WIN, FLOOR, START, FADE, MIN = 30.0, 38.0, 0.85, 70.0, 0.0042, 0.6
WEAR_LOSS = 0.08


def window(t):
    x = (t - OPT) / WIN
    return FLOOR + (1 - FLOOR) * math.exp(-x * x)


def faded(t):
    if t <= START:
        return window(t)
    return max(MIN, window(START) - FADE * (t - START))


def stanford(t):
    # Kobayashi, Weber, Gerdes, arXiv:2407.12989, Eq. 20 and Table I,
    # scaled to 1 at 30 C.
    return (1.070 - 3.967e-3 * t) / (1.070 - 3.967e-3 * 30)


def x(t):
    return L + (t - T_LO) / (T_HI - T_LO) * (W - L - R)


def y(g):
    return T + (G_HI - g) / (G_HI - G_LO) * (H - T - B)


def line(f, colour, dash=""):
    pts = " ".join(f"{x(t):.1f},{y(f(t)):.1f}" for t in range(0, 201, 2)
                   if G_LO <= f(t) <= G_HI)
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return f'<polyline points="{pts}" fill="none" stroke="{colour}" stroke-width="2"{d}/>'


def main():
    out = sys.argv[1]
    svg = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" font-family="sans-serif" font-size="12">',
           f'<rect width="{W}" height="{H}" fill="white"/>',
           f'<text x="{L}" y="22" font-size="14">Tyre grip against grip temperature (D-150)</text>']
    for t in range(0, 201, 20):
        svg.append(f'<line x1="{x(t)}" y1="{T}" x2="{x(t)}" y2="{H - B}" stroke="#eee"/>')
        svg.append(f'<text x="{x(t)}" y="{H - B + 16}" text-anchor="middle">{t}</text>')
    for k in range(5, 11):
        g = k / 10
        svg.append(f'<line x1="{L}" y1="{y(g)}" x2="{W - R}" y2="{y(g)}" stroke="#eee"/>')
        svg.append(f'<text x="{L - 6}" y="{y(g) + 4}" text-anchor="end">{g:.1f}</text>')
    svg.append(f'<text x="{(L + W - R) / 2}" y="{H - 18}" text-anchor="middle">grip temperature, C (0.6 tread surface + 0.4 core)</text>')
    svg.append(f'<text x="18" y="{(T + H - B) / 2}" transform="rotate(-90 18 {(T + H - B) / 2})" text-anchor="middle">grip vs best temperature</text>')
    for k, arg in enumerate(sys.argv[2:]):
        label, path = arg.split("=", 1)
        c = COLOURS[k % len(COLOURS)]
        for r in csv.DictReader(open(path, encoding="utf-8")):
            t = 0.6 * float(r["surface_c"]) + 0.4 * float(r["core_c"])
            g = float(r["grip"]) / (1 - WEAR_LOSS * float(r["wear"]))
            if T_LO <= t <= T_HI:
                svg.append(f'<circle cx="{x(t):.1f}" cy="{y(g):.1f}" r="1.6" fill="{c}" fill-opacity="0.5"/>')
        svg.append(f'<circle cx="{W - 300}" cy="{T + 90 + 18 * k}" r="4" fill="{c}"/>')
        svg.append(f'<text x="{W - 290}" y="{T + 94 + 18 * k}">{label}</text>')
    svg.append(line(window, "#868e96", "6 4"))
    svg.append(line(stanford, "#e8590c", "2 3"))
    svg.append(line(faded, "#212529"))
    for k, (c, dash, text) in enumerate([
            ("#212529", "", "model now: D-109 window, linear fade above 70 C"),
            ("#868e96", "6 4", "model before: flat 0.85 floor"),
            ("#e8590c", "2 3", "Stanford drift fit (Supra), unverified here")]):
        yy = T + 10 + 18 * k
        svg.append(f'<line x1="{W - 330}" y1="{yy}" x2="{W - 300}" y2="{yy}" stroke="{c}" stroke-width="2" stroke-dasharray="{dash}"/>')
        svg.append(f'<text x="{W - 290}" y="{yy + 4}">{text}</text>')
    svg.append("</svg>")
    open(out, "w", encoding="utf-8", newline="\n").write("\n".join(svg) + "\n")


main()
