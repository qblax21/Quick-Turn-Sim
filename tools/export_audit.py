# SPDX-License-Identifier: Apache-2.0
"""Release export audit (D-163), run by CI after packaging the demo.

    python tools/export_audit.py EXPORT_DIR ZIP [BASELINE_FILE]

1. Lists the 20 biggest files of the export.
2. Fails if any pack (.pck) holds something that must not ship: the store
   kit's output (trailer, soundtrack, screenshots), anything from out/, or
   audio and video files (the game's sound is synthesised, D-161).
3. Notes (since D-172, no longer fails) if the zip is more than 5 % bigger
   than the last release's, from
   tools/release_size.txt ("zip_bytes N").
"""
import os
import re
import sys

FORBIDDEN = re.compile(
    rb"(?:^|[/\\])out[/\\]|trailer_|steam_kit/|screenshot_\d|"
    rb"\.(?:wav|ogg|mp3|mp4|webm|avi|flac)\b",
    re.IGNORECASE,
)
GROWTH_LIMIT = 1.05


def main() -> int:
    export, zip_path = sys.argv[1], sys.argv[2]
    baseline_file = sys.argv[3] if len(sys.argv) > 3 else os.path.join(
        os.path.dirname(__file__), "release_size.txt")
    files = []
    for root, _, names in os.walk(export):
        for n in names:
            p = os.path.join(root, n)
            files.append((os.path.getsize(p), os.path.relpath(p, export)))
    files.sort(reverse=True)
    total = sum(s for s, _ in files)
    print(f"export: {len(files)} files, {total / 1048576:.2f} MB; the 20 biggest:")
    for s, p in files[:20]:
        print(f"  {s / 1048576:8.3f} MB  {p}")
    ok = True
    for _, p in files:
        if not p.lower().endswith(".pck"):
            if FORBIDDEN.search(p.replace("\\", "/").encode()):
                print(f"FAIL: {p} must not ship")
                ok = False
            continue
        data = open(os.path.join(export, p), "rb").read()
        hits = sorted({m.group(0).decode(errors="replace") for m in FORBIDDEN.finditer(data)})
        # The store kit's renderer script is code, not its output.
        hits = [h for h in hits if h not in ("steam_kit/",)]
        if hits:
            print(f"FAIL: {p} holds files that must not ship: {hits[:8]}")
            ok = False
    size = os.path.getsize(zip_path)
    base = None
    if os.path.exists(baseline_file):
        for line in open(baseline_file, encoding="utf-8"):
            m = re.match(r"\s*zip_bytes\s+(\d+)", line)
            if m:
                base = int(m.group(1))
    if base:
        growth = size / base
        print(f"zip: {size} bytes ({size / 1048576:.2f} MB); last release {base} bytes; {100 * (growth - 1):+.1f} % (limit +{100 * (GROWTH_LIMIT - 1):.0f} %)")
        # D-172: reported, not a failure; the size limit is the 10 GB
        # install budget in tools/demo_budget.txt. A jump here is worth a look.
        if growth > GROWTH_LIMIT:
            print("note: the zipped export grew more than 5 % over the last release")
    else:
        print(f"zip: {size} bytes; no baseline in {baseline_file}")
    print("export audit: " + ("ok" if ok else "FAILED"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
