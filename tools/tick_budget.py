# SPDX-License-Identifier: Apache-2.0
"""Physics tick-time budget (D-164), for CI.

    qts-sim tick-bench | python tools/tick_budget.py [BASELINE]

Reads the `budget RUN p50 X p99 Y` lines of `qts-sim tick-bench`, prints them
next to tools/tick_budget.txt and fails if any run's p99 is more than 10 %
over its baseline. The baseline is measured on the CI runner, since tick
times depend on the machine; refresh it from a CI log when a change is meant
to cost time, and say so in DECISIONS.md.
"""
import re
import sys

LIMIT = 1.10


def parse(lines):
    out = {}
    for line in lines:
        m = re.match(r"\s*budget\s+(\S+)\s+p50\s+([\d.]+)\s+p99\s+([\d.]+)(?:\s+cal\s+([\d.]+))?", line)
        if m:
            # Tick microseconds per millisecond of the calibration workload
            # timed in the same run, so a faster or slower runner moves both
            # alike (CI runners differ by a third from run to run).
            cal = float(m.group(4)) if m.group(4) else 1.0
            out[m.group(1)] = (float(m.group(2)) / cal, float(m.group(3)) / cal)
    return out


def main() -> int:
    baseline_path = sys.argv[1] if len(sys.argv) > 1 else "tools/tick_budget.txt"
    text = sys.stdin.read()
    print(text, end="")
    now = parse(text.splitlines())
    try:
        base = parse(open(baseline_path, encoding="utf-8").read().splitlines())
    except FileNotFoundError:
        base = {}
    if not now:
        print("FAIL: no budget lines from qts-sim tick-bench")
        return 1
    ok = True
    print("tick time per ms of the calibration workload:")
    print(f"{'run':<26} {'p50':>8} {'base':>8} {'p99':>8} {'base':>8} {'p99 change':>11}")
    for run, (p50, p99) in sorted(now.items()):
        b = base.get(run)
        if b is None:
            print(f"{run:<26} {p50:8.2f} {'-':>8} {p99:8.2f} {'-':>8}  (no baseline)")
            continue
        change = p99 / b[1] - 1.0
        flag = "  FAIL" if p99 > b[1] * LIMIT else ""
        print(f"{run:<26} {p50:8.2f} {b[0]:8.2f} {p99:8.2f} {b[1]:8.2f} {100 * change:+10.1f}%{flag}")
        ok = ok and not flag
    print("tick budget: " + ("ok" if ok else "FAILED: p99 more than 10 % over the baseline"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
