# SPDX-License-Identifier: Apache-2.0
"""Physics tick-time budget (D-164, per CPU model since D-177), for CI.

    { echo "cpu MODEL"; qts-sim tick-bench; } | python tools/tick_budget.py [BASELINE]

Reads the `cpu` line and the `budget RUN p50 X p99 Y cal C` lines of
`qts-sim tick-bench`, prints them next to tools/tick_budget.txt and fails if
any run's p99 is more than 10 % over its baseline.

Tick times are divided by a calibration workload timed in the same run, but
GitHub's runners come in more than one CPU model and the ratio differs
between them by about a fifth (D-177), more than the 10 % limit. So the
baseline file holds one set per CPU model (`cpu MODEL` starts a set). On a
model with its own set the gate is strict. On a model without one, it passes
if the run is within 10 % of any set and prints the lines to add for that
model. Refresh a set from a CI log when a change is meant to cost time, and
say so in DECISIONS.md.
"""
import re
import sys

LIMIT = 1.10


def parse(lines):
    """{cpu model or "": {run: (p50, p99)}} and the cpu named in `lines`."""
    sets = {}
    cpu = ""
    for line in lines:
        line = line.lstrip("\ufeff")
        c = re.match(r"\s*cpu\s+(.+?)\s*$", line)
        if c:
            cpu = c.group(1)
            continue
        m = re.match(r"\s*budget\s+(\S+)\s+p50\s+([\d.]+)\s+p99\s+([\d.]+)(?:\s+cal\s+([\d.]+))?", line)
        if m:
            # Tick microseconds per millisecond of the calibration workload.
            cal = float(m.group(4)) if m.group(4) else 1.0
            sets.setdefault(cpu, {})[m.group(1)] = (float(m.group(2)) / cal, float(m.group(3)) / cal)
    return sets, cpu


def check(now, base):
    """Rows and whether every run is within the limit of `base`."""
    rows, ok = [], True
    for run, (p50, p99) in sorted(now.items()):
        b = base.get(run)
        if b is None:
            rows.append(f"{run:<26} {p50:8.2f} {'-':>8} {p99:8.2f} {'-':>8}  (no baseline)")
            continue
        flag = "  FAIL" if p99 > b[1] * LIMIT else ""
        rows.append(f"{run:<26} {p50:8.2f} {b[0]:8.2f} {p99:8.2f} {b[1]:8.2f} {100 * (p99 / b[1] - 1):+10.1f}%{flag}")
        ok = ok and not flag
    return rows, ok


def main() -> int:
    baseline_path = sys.argv[1] if len(sys.argv) > 1 else "tools/tick_budget.txt"
    text = sys.stdin.read()
    print(text, end="")
    sets, cpu = parse(text.splitlines())
    now = next(iter(sets.values()), {})
    try:
        base_sets, _ = parse(open(baseline_path, encoding="utf-8").read().splitlines())
    except FileNotFoundError:
        base_sets = {}
    if not now:
        print("FAIL: no budget lines from qts-sim tick-bench")
        return 1
    header = f"{'run':<26} {'p50':>8} {'base':>8} {'p99':>8} {'base':>8} {'p99 change':>11}"
    print(f"cpu: {cpu or 'not given'}")
    print("tick time per ms of the calibration workload:")
    if cpu and cpu in base_sets:
        rows, ok = check(now, base_sets[cpu])
        print(header)
        print("\n".join(rows))
        print("tick budget: " + ("ok" if ok else "FAILED: p99 more than 10 % over this CPU's baseline"))
        return 0 if ok else 1
    # No set for this model: within 10 % of any set passes.
    best = None
    for model, base in sorted(base_sets.items()):
        rows, ok = check(now, base)
        print(f"against the set for {model or 'an unnamed CPU'}:")
        print(header)
        print("\n".join(rows))
        best = best or ok
    print(f"NOTE: no baseline for this CPU; add these lines to {baseline_path}:")
    print(f"cpu {cpu}")
    for line in text.splitlines():
        if line.strip().startswith("budget "):
            print(line.strip())
    print("tick budget: " + ("ok (within 10 % of a recorded set)" if best else "FAILED: p99 more than 10 % over every recorded set"))
    return 0 if best else 1


if __name__ == "__main__":
    sys.exit(main())
