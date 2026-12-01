"""Estimates the size of a Steam update between two builds (D-152).

    py tools/patch_size.py OLD_DIR NEW_DIR

SteamPipe stores files in chunks of up to 1 MB and an update downloads the
chunks that changed. This counts it the conservative way: each file is cut
into fixed 1 MiB blocks from its start, and a block counts in full when any
byte in it differs (a new file counts in full, a removed one not at all).
Steam can also match data that moved within a file, so the real update can
be smaller than this, not larger. Sizes are before Steam's compression.

Prints one line per file that changed and the total; exits 0.
"""
import hashlib
import os
import sys

CHUNK = 1 << 20


def blocks(path):
    out = []
    with open(path, "rb") as f:
        while True:
            b = f.read(CHUNK)
            if not b:
                return out
            out.append((len(b), hashlib.sha1(b).digest()))


def files(root):
    found = {}
    for d, _, names in os.walk(root):
        for n in names:
            p = os.path.join(d, n)
            found[os.path.relpath(p, root).replace(os.sep, "/")] = p
    return found


def main():
    old, new = files(sys.argv[1]), files(sys.argv[2])
    total = changed_total = identical = 0
    rows = []
    for rel in sorted(new):
        nb = blocks(new[rel])
        size = sum(n for n, _ in nb)
        total += size
        if rel not in old:
            rows.append((rel, size, size, "new"))
            changed_total += size
            continue
        ob = blocks(old[rel])
        changed = sum(n for i, (n, h) in enumerate(nb) if i >= len(ob) or ob[i][1] != h)
        if changed == 0 and len(ob) == len(nb):
            identical += 1
            continue
        rows.append((rel, size, changed, "changed"))
        changed_total += changed
    for rel, size, changed, kind in rows:
        print(f"  {kind:<8} {rel:<48} {size / 1e6:8.2f} MB, {changed / 1e6:6.2f} MB to download")
    removed = sorted(set(old) - set(new))
    for rel in removed:
        print(f"  removed  {rel}")
    print(f"{len(new)} files, {total / 1e6:.2f} MB; {identical} byte-identical, "
          f"{len(rows)} changed or new, {len(removed)} removed")
    print(f"update estimate: {changed_total / 1e6:.2f} MB (whole 1 MiB blocks, before compression)")


main()
