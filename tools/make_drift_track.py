# SPDX-License-Identifier: Apache-2.0
"""Writes a drift track's data file from a corner list (D-143).

    py tools/make_drift_track.py            writes data/tracks/brackenfold_hill.toml
    py tools/make_drift_track.py --svg F    also draws the plan to F

The layout is a list of straights and arcs. Two straights are left open and
solved so the lap closes exactly, and the last corner's angle makes the
heading close. From the same geometry it writes the road, the track limits,
paved run-off and exit kerbs at every corner, barriers on the outside of
each corner, the drift zones with their painted clipping points (D-114),
timing gates, trees and the elevation profile, and it checks that parts
of the course that are not neighbours stay far enough apart for the
terrain to blend between them (track.rs: twice corridor plus blend).
"""

import math
import sys

TRACK_ID = "brackenfold_hill"
NAME = "Brackenfold Hill"
ROAD_HALF = 7.0
LIMITS_HALF = 8.2
RUNOFF_HALF = 17.0
CORRIDOR = 9.0
BLEND = 16.0
BARRIER_OFFSET = 26.0
ICP_OFFSET = 7.6
OCZ_OFFSET = 6.0

# (kind, value, angle, name). Arcs: radius m, angle degrees (negative turns
# right; the lap runs clockwise). "open" straights are solved for closure;
# the corner marked "close" takes whatever angle closes the heading.
LAYOUT = [
    ("straight", 55.0, None, None),
    ("arc", 39.0, -85.0, "T1"),
    ("straight", 40.0, None, None),
    ("arc", 28.0, 90.0, "T2"),
    ("arc", 47.0, -120.0, "T3"),
    ("open", 40.0, None, "A"),
    ("arc", 40.0, 65.0, "T4"),
    ("straight", 12.0, None, None),
    ("arc", 35.0, -130.0, "T5"),
    ("straight", 40.0, None, None),
    ("arc", 26.0, -110.0, "T6"),
    ("arc", 34.0, 125.0, "T7"),
    ("straight", 45.0, None, None),
    ("arc", 34.0, -135.0, "T8"),
    ("straight", 15.0, None, None),
    ("arc", 44.0, 80.0, "T9"),
    ("open", 40.0, None, "B"),
    ("arc", 35.0, -65.0, "T10"),
    ("straight", 45.0, None, None),
    ("arc", 48.0, None, "close"),
    ("straight", 45.0, None, None),
]


def walk(segments, step=1.0):
    """Points every `step` m: (s, x, y, heading)."""
    x = y = h = s = 0.0
    pts = [(0.0, 0.0, 0.0, 0.0)]
    ends = []
    for kind, a, b in segments:
        if kind == "straight":
            n = max(1, int(math.ceil(a / step)))
            for i in range(1, n + 1):
                d = a * i / n
                pts.append((s + d, x + d * math.cos(h), y + d * math.sin(h), h))
            x += a * math.cos(h)
            y += a * math.sin(h)
            s += a
        else:
            r, ang = a, math.radians(b)
            length = r * abs(ang)
            sign = 1.0 if ang > 0 else -1.0
            cx, cy = x - sign * r * math.sin(h), y + sign * r * math.cos(h)
            n = max(1, int(math.ceil(length / step)))
            for i in range(1, n + 1):
                hh = h + ang * i / n
                pts.append((s + length * i / n, cx + sign * r * math.sin(hh), cy - sign * r * math.cos(hh), hh))
            h += ang
            x, y = cx + sign * r * math.sin(h), cy - sign * r * math.cos(h)
            s += length
        ends.append(s)
    return pts, ends, (x, y, h)


def build():
    # The closing corner's angle: the arcs turn -360 degrees in all.
    turned = sum(e[2] for e in LAYOUT if e[0] == "arc" and e[2] is not None)
    close = -360.0 - turned

    def segs(a_len, b_len):
        out = []
        for kind, v, ang, name in LAYOUT:
            if kind == "open":
                out.append(("straight", a_len if name == "A" else b_len, None))
            elif kind == "arc":
                out.append(("arc", v, close if name == "close" else ang))
            else:
                out.append(("straight", v, None))
        return out

    # The end point is linear in the two open lengths: solve for (0, 0).
    def end(a, b):
        return walk(segs(a, b), 5.0)[2][:2]

    e0, ea, eb = end(0, 0), end(1, 0), end(0, 1)
    da = (ea[0] - e0[0], ea[1] - e0[1])
    db = (eb[0] - e0[0], eb[1] - e0[1])
    det = da[0] * db[1] - da[1] * db[0]
    a = (-e0[0] * db[1] + e0[1] * db[0]) / det
    b = (-da[0] * e0[1] + da[1] * e0[0]) / det
    if a < 15.0 or b < 15.0:
        sys.exit(f"closure needs straights of {a:.1f} m and {b:.1f} m: change the layout")
    return segs(a, b), close


def main():
    segments, close = build()
    pts, ends, last = walk(segments, 1.0)
    total = ends[-1]
    if math.hypot(last[0], last[1]) > 0.01:
        sys.exit(f"does not close: {last}")

    def at(s):
        s %= total
        i = min(int(s), len(pts) - 2)
        p0, p1 = pts[i], pts[i + 1]
        k = (s - p0[0]) / max(p1[0] - p0[0], 1e-9)
        return (p0[1] + k * (p1[1] - p0[1]), p0[2] + k * (p1[2] - p0[2]), p0[3] + k * (p1[3] - p0[3]))

    def offset(s, off):
        x, y, h = at(s)
        return (x - off * math.sin(h), y + off * math.cos(h))

    # Clearance: parts more than 150 m apart along the lap keep 2 x
    # (corridor + blend) + 2 m between centre lines.
    need = 2 * (CORRIDOR + BLEND) + 2.0
    worst = (1e9, 0, 0)
    for i in range(0, len(pts), 3):
        for j in range(i + 1, len(pts), 3):
            sep = min(pts[j][0] - pts[i][0], total - (pts[j][0] - pts[i][0]))
            if sep < 150.0:
                continue
            d = math.hypot(pts[i][1] - pts[j][1], pts[i][2] - pts[j][2])
            if d < worst[0]:
                worst = (d, pts[i][0], pts[j][0])
    if worst[0] < need:
        sys.exit(f"too close: {worst[0]:.1f} m between {worst[1]:.0f} m and {worst[2]:.0f} m (need {need:.0f})")

    # Corners, with their extent along the lap.
    corners = []
    s0 = 0.0
    names = [e[3] for e in LAYOUT]
    prev_end_arc = False
    for (kind, v, ang), e, name in zip(segments, ends, names):
        if kind == "arc":
            corners.append({"name": "T%d" % (len(corners) + 1) if name == "close" else name,
                            "from": s0, "to": e, "radius": v, "angle": ang, "linked": prev_end_arc})
            prev_end_arc = True
        else:
            # A short link still counts as linked: the zone starts at the
            # corner itself, not 10 m before it while the car is still
            # coming out of the last corner's slide (the judge zeroes half
            # a second of sliding the wrong way inside a zone).
            prev_end_arc = v < 25.0
        s0 = e

    # Elevation: about 24 m of relief, grades kept under about 10 percent.
    # A climb through T1-T3 to a crest at T4, a dip into T5, up again along
    # the T6-T8 ridge, then down through the T9-T10 esses to the line.
    c = {k["name"]: k for k in corners}
    profile = [
        (0.0, 0.0),
        (c["T1"]["from"], 1.0),
        (c["T2"]["from"], 5.0),
        (c["T3"]["to"], 11.0),
        (c["T4"]["from"] + 0.5 * (c["T4"]["to"] - c["T4"]["from"]), 14.5),
        (c["T5"]["from"] + 0.5 * (c["T5"]["to"] - c["T5"]["from"]), 9.0),
        (c["T6"]["from"], 10.0),
        (c["T7"]["to"], 18.0),
        (c["T8"]["from"] + 0.5 * (c["T8"]["to"] - c["T8"]["from"]), 22.0),
        (c["T9"]["to"], 14.0),
        (c["T10"]["to"], 7.5),
        (corners[-1]["to"], 1.5),
        (total - 20.0, 0.0),
        (total, 0.0),
    ]
    for (s1, h1), (s2, h2) in zip(profile, profile[1:]):
        if s2 <= s1:
            sys.exit("elevation points out of order")
        g = abs(h2 - h1) / (s2 - s1)
        if g > 0.105:
            sys.exit(f"grade {100 * g:.1f} % between {s1:.0f} and {s2:.0f} m")
    grades = [abs(h2 - h1) / (s2 - s1) for (s1, h1), (s2, h2) in zip(profile, profile[1:])]

    xs = [p[1] for p in pts]
    ys = [p[2] for p in pts]
    extent = max(max(map(abs, xs)), max(map(abs, ys))) + 260.0

    out = []
    w = out.append
    w("# SPDX-License-Identifier: CC-BY-4.0")
    w(f"# {NAME}: a FICTIONAL hillside drift course (D-143).")
    w("#")
    w("# Original layout, placeholder quality, not a copy of any real venue.")
    w("# Written by tools/make_drift_track.py; edit the layout there. Distances in")
    w("# metres, angles in degrees; negative arcs turn right, so the lap runs")
    w("# clockwise. A 14 m road with paved run-off at every corner and painted")
    w("# clipping points. No long straight and no big carousel: short links")
    w(f"# between {len(corners)} corners of {min(k['radius'] for k in corners):.0f} to "
      f"{max(k['radius'] for k in corners):.0f} m radius, on a hillside with "
      f"{max(h for _, h in profile) - min(h for _, h in profile):.0f} m of relief.")
    w("#")
    w("#   distance  element")
    s = 0.0
    for (kind, v, ang), e, name in zip(segments, ends, names):
        if kind == "straight":
            w(f"#   {s:7.0f}   straight, {v:.0f} m")
        else:
            nm = next(k["name"] for k in corners if abs(k["from"] - s) < 1e-6)
            w(f"#   {s:7.0f}   {nm}: {'left' if ang > 0 else 'right'}, {abs(ang):.0f} degrees, radius {v:.0f} m")
        s = e
    w("")
    w(f'id = "{TRACK_ID}"')
    w(f'name = "{NAME}"')
    w(f'description = "Fictional {total / 1000:.2f} km hillside drift course: {len(corners)} linked corners of '
      f'{min(k["radius"] for k in corners):.0f} to {max(k["radius"] for k in corners):.0f} m radius with short links, '
      f'{max(h for _, h in profile) - min(h for _, h in profile):.0f} m of climb and drop, a crest, a dip and downhill esses, '
      f'with paved run-off and painted clipping points."')
    w('default_surface = "dirt"')
    w("air_temp_c = 20.0")
    w("road_temp_c = 28.0")
    w(f"ground_half_extent_m = {math.ceil(extent / 50) * 50:.1f}")
    w("")
    w("[spawn]\nx = 0.0\ny = 0.0\nheading_deg = 0.0")
    w("")
    w('[[paths]]\nid = "circuit"\nstart_x = 0.0\nstart_y = 0.0\nstart_heading_deg = 0.0\nsegments = [')
    for (kind, v, ang), name in zip(segments, names):
        if kind == "straight":
            w(f'    {{ kind = "straight", length_m = {v:.3f} }},')
        else:
            nm = next(k["name"] for k in corners if abs(k["radius"] - v) < 1e-9 and abs(k["angle"] - ang) < 1e-9)
            w(f'    {{ kind = "arc", radius_m = {v:.3f}, angle_deg = {ang:.3f} }},  # {nm}')
    w("]")
    w("")
    w("# Track limits: the road and the kerbs. Run-off is paved but beyond them.")
    w(f'[track_limits]\npath = "circuit"\nhalf_width_m = {LIMITS_HALF}')
    w("")
    w(f'[[regions]]\nkind = "path"\nsurface = "tarmac"\npath = "circuit"\nfrom_m = 0.0\nto_m = {total:.1f}\nhalf_width_m = {ROAD_HALF}')
    w("")
    w("# Paved run-off, 10 m beyond the road edge, through every corner and")
    w("# 30 m either side of it.")
    for k in corners:
        w(f'\n[[regions]]\nkind = "path"\nsurface = "tarmac"\npath = "circuit"\n'
          f"from_m = {max(0.0, k['from'] - 30):.1f}\nto_m = {min(total, k['to'] + 30):.1f}\nhalf_width_m = {RUNOFF_HALF}")
    w("")
    w("# Low rumble kerbs, 1.2 m wide and 30 mm high, on the outside of each")
    w("# corner's exit, where the rear of a car in a slide runs out to.")
    for k in corners:
        side = "left" if k["angle"] < 0 else "right"
        a = k["from"] + 0.6 * (k["to"] - k["from"])
        w(f'\n[[regions]]\nkind = "kerb"\nsurface = "kerb"\npath = "circuit"\n'
          f"from_m = {a:.1f}\nto_m = {min(total, k['to'] + 15):.1f}\nside = \"{side}\"\ninner_m = 7.0\nwidth_m = 1.2\nheight_m = 0.03")
    w("")
    gates = [("start_finish", 30.0, ROAD_HALF)] + [("checkpoint", round(total * f / 10) * 10, RUNOFF_HALF) for f in (0.3, 0.55, 0.8)]
    for kind, s, hw in gates:
        w(f'[[gates]]\nkind = "{kind}"\npath = "circuit"\nat_m = {s:.1f}\nhalf_width_m = {hw}\n')
    w("# Clipping points, painted: they have no effect on the simulation.")
    zones = []
    for k in corners:
        right = k["angle"] < 0
        icp_off = -ICP_OFFSET if right else ICP_OFFSET
        ocz_off = OCZ_OFFSET if right else -OCZ_OFFSET
        length = k["to"] - k["from"]
        z = {
            "name": k["name"],
            "from": k["from"] if k["linked"] else k["from"] - 10.0,
            "to": k["to"],
            "icp": k["from"] + 0.5 * length,
            "icp_off": icp_off,
            "ocz_from": k["from"] + 0.25 * length,
            "ocz_to": k["from"] + 0.75 * length,
            "ocz_off": ocz_off,
        }
        zones.append(z)
        cx, cy = offset(z["icp"], icp_off)
        w(f'\n[[markers]]\nkind = "circle"\ncenter_x = {cx:.2f}\ncenter_y = {cy:.2f}\nradius_m = 0.9\nlabel = "ICP {k["name"]}"')
        for i in range(3):
            s1 = z["ocz_from"] + (z["ocz_to"] - z["ocz_from"]) * i / 3
            s2 = z["ocz_from"] + (z["ocz_to"] - z["ocz_from"]) * (i + 1) / 3
            x1, y1 = offset(s1, ocz_off)
            x2, y2 = offset(s2, ocz_off)
            w(f'\n[[markers]]\nkind = "line"\nx1 = {x1:.2f}\ny1 = {y1:.2f}\nx2 = {x2:.2f}\ny2 = {y2:.2f}\nlabel = "OCZ {k["name"]}"')
    w("")
    w('[drift]\npath = "circuit"')
    for z in zones:
        w(f'\n[[drift.zones]]\nname = "{z["name"]}"\nfrom_m = {z["from"]:.1f}\nto_m = {z["to"]:.1f}\n'
          f"icp_at_m = {z['icp']:.1f}\nicp_offset_m = {z['icp_off']}\nocz_from_m = {z['ocz_from']:.1f}\n"
          f"ocz_to_m = {z['ocz_to']:.1f}\nocz_offset_m = {z['ocz_off']}")
    w("")
    w("[trees]\nseed = 47\nspacing_m = 9.0\nper_point = 3\nkeep_clear_m = 34.0\nreach_m = 90.0")
    w("")
    w(f"# Barriers on the outside of each corner, {BARRIER_OFFSET:.0f} m from the centre line.")
    for k in corners:
        off = BARRIER_OFFSET if k["angle"] < 0 else -BARRIER_OFFSET
        w(f'\n[[barriers]]\npath = "circuit"\nfrom_m = {max(0.0, k["from"] - 20):.1f}\nto_m = {min(total, k["to"] + 19):.1f}\noffset_m = {off}')
    w("")
    w("# The hillside: the road follows this profile, and the ground around it")
    w("# blends into terrain shaped from the same points.")
    w(f'[terrain]\npath = "circuit"\ncorridor_half_width_m = {CORRIDOR}\nblend_m = {BLEND}\nelevation = [')
    for s, h in profile:
        w(f"    {{ at_m = {s:.1f}, height_m = {h:.1f} }},")
    w("]")
    text = "\n".join(out) + "\n"
    with open(f"data/tracks/{TRACK_ID}.toml", "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    print(f"{TRACK_ID}: {total:.1f} m, {len(corners)} corners, closing corner {close:.1f} deg, "
          f"closest non-neighbours {worst[0]:.1f} m, steepest grade {100 * max(grades):.1f} %")
    for k in corners:
        print(f"  {k['name']:4} {'L' if k['angle'] > 0 else 'R'} {abs(k['angle']):5.1f} deg r {k['radius']:4.0f} m")
    straights = [seg[1] for seg in segments if seg[0] == "straight"]
    print(f"  longest straight {max(straights):.1f} m")

    if "--svg" in sys.argv:
        f = sys.argv[sys.argv.index("--svg") + 1]
        minx, maxx, miny, maxy = min(xs), max(xs), min(ys), max(ys)
        pad = 40
        W, H = maxx - minx + 2 * pad, maxy - miny + 2 * pad
        tx = lambda x: x - minx + pad
        ty = lambda y: maxy - y + pad
        line = " ".join(f"{tx(p[1]):.1f},{ty(p[2]):.1f}" for p in pts[::2])
        svg = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W:.0f} {H:.0f}" width="{W * 1.5:.0f}" height="{H * 1.5:.0f}">',
               '<rect width="100%" height="100%" fill="#f4f1e8"/>',
               f'<polyline points="{line}" fill="none" stroke="#333" stroke-width="14" stroke-linejoin="round"/>']
        for k in corners:
            x, y, _ = at(k["from"] + 0.5 * (k["to"] - k["from"]))
            svg.append(f'<text x="{tx(x):.0f}" y="{ty(y):.0f}" font-size="14" fill="#c33" font-family="sans-serif">{k["name"]}</text>')
        svg.append(f'<circle cx="{tx(0):.0f}" cy="{ty(0):.0f}" r="6" fill="#2a2"/></svg>')
        with open(f, "w", encoding="utf-8") as fh:
            fh.write("\n".join(svg))


if __name__ == "__main__":
    main()
