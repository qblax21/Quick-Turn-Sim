#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Launch-to-driving check on Linux (D-160), for CI: starts the packaged demo
# with --startup-bench (the Tern GT on Ridgeline as soon as the menu is up,
# no device opened) and reads when the first frame with the car on track
# was drawn and the peak resident memory. Three kinds of run:
#   warm      files in the page cache, as on a second launch;
#   cold      the page cache dropped first (needs sudo), as after a reboot;
#   throttled cold, and the game's reads limited to THROTTLE_MBPS through
#             a cgroup (systemd-run, needs sudo): a slow disk, measured.
# Fails if a warm Very Low run takes more than MAX_S, or the headless run
# (the game with no renderer) more than MAX_MB of RAM; see the gate below.
# The first run is a first launch, shaders compiled from nothing on the
# software renderer: reported, not gated.
#   tools/startup_check.sh DIR [PRESET] [RUNS]
set -u
dir=${1:?game folder}
preset=${2:-VeryLow}
runs=${3:-3}
MAX_S=${MAX_S:-4.0}
MAX_MB=${MAX_MB:-300}
THROTTLE_MBPS=${THROTTLE_MBPS:-20}
exe=$(ls "$dir"/*.x86_64 | head -1)
out=${OUT:-startup_check.txt}

render=()
if [ "$preset" = "VeryLow" ]; then
    render=(--rendering-method gl_compatibility --rendering-driver opengl3)
fi

# One X server for every run, so its start is not counted.
if [ -z "${DISPLAY:-}" ]; then
    Xvfb :97 -screen 0 1280x800x24 >/dev/null 2>&1 &
    xvfb_pid=$!
    export DISPLAY=:97
    sleep 2
fi

drop_caches() {
    sync
    echo 3 | sudo tee /proc/sys/vm/drop_caches >/dev/null
}

# The block device under the game, for the read limit.
device() {
    local src
    src=$(findmnt -no SOURCE --target "$dir" | sed 's/\[.*//')
    # The whole disk, not the partition: cgroup limits take a disk.
    local disk
    disk=$(lsblk -no PKNAME "$src" 2>/dev/null | head -1)
    if [ -n "$disk" ]; then echo "/dev/$disk"; else echo "$src"; fi
}

# One run: KIND -> prints "kind seconds ram_mb read_mb"
run_once() {
    local kind=$1 log t0 line pid prefix=()
    log=$(mktemp)
    case $kind in
        cold) drop_caches ;;
        throttled)
            drop_caches
            prefix=(sudo env DISPLAY="$DISPLAY" systemd-run --quiet --scope --uid="$(id -u)" --gid="$(id -g)"
                -p "IOReadBandwidthMax=$(device) ${THROTTLE_MBPS}M" --) ;;
    esac
    t0=$(date +%s.%N)
    local how=("${render[@]}")
    # Headless: no renderer at all, for the game's own RAM (see the gate).
    if [ "$kind" = headless ]; then how=(--headless); fi
    "${prefix[@]}" "$exe" --resolution 1280x720 --audio-driver Dummy "${how[@]}" -- "--startup-bench=$preset" >"$log" 2>&1 &
    pid=$!
    line=""
    for _ in $(seq 1 1200); do
        # The whole line: stdout may be flushed part way through it.
        line=$(grep -m1 "^startup bench.*RAM peak [0-9]* MB" "$log" || true)
        [ -n "$line" ] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    # Bytes read from storage: the game's own count in its startup line
    # (D-179). Read from outside it was always 0: pgrep found the sudo or
    # systemd-run wrapper, or the game had gone.
    local read_kb
    read_kb=$(sed -n 's/.*disk read \([0-9.]*\) MB.*/\1/p' <<<"$line" | awk '{print int($1 * 1024)}')
    read_kb=${read_kb:-0}
    wait "$pid" 2>/dev/null
    if [ -z "$line" ]; then
        echo "$kind run: no startup line" >&2
        tail -20 "$log" >&2
        rm -f "$log"
        return 1
    fi
    rm -f "$log"
    echo "  $line" >&2
    # "... car on track at N ms after engine start, unix U, RAM peak M MB"
    local unix ram video
    unix=$(sed -n 's/.*unix \([0-9.]*\).*/\1/p' <<<"$line")
    ram=$(sed -n 's/.*RAM peak \([0-9]*\) MB.*/\1/p' <<<"$line")
    video=$(sed -n 's/.*video \([0-9]*\) MB.*/\1/p' <<<"$line")
    if [ -z "$unix" ] || [ -z "$ram" ] || [ "$ram" = 0 ]; then
        echo "$kind run: could not read the startup line" >&2
        return 1
    fi
    awk -v k="$kind" -v t0="$t0" -v u="$unix" -v r="$ram" -v v="${video:-0}" -v kb="$read_kb" \
        'BEGIN { printf "%s %.2f %d %.1f %d\n", k, u - t0, r - v, kb / 1024, r }'
}

status=0
echo "read limit device: $(device)"
{
    echo "startup check: $exe, preset $preset; kind, launch to driving s, peak RAM without video MB, read from disk MB, peak RAM MB"
    for kind in warm cold throttled headless; do
        for i in $(seq 1 "$runs"); do
            if [ "$kind" != warm ] && [ "$i" -gt 1 ]; then break; fi
            k=$kind
            if [ "$kind" = warm ] && [ "$i" = 1 ]; then k=first; fi
            run_once "$k" || echo "$k failed"
        done
    done
} >"$out"
cat "$out"

# The gate. Time: every warm run (after the first) within MAX_S. RAM: the
# headless run within MAX_MB. With no GPU the runner renders on Mesa's
# software renderer, whose own buffers, compiled shaders and threads add
# well over 100 MB that no GPU machine has (D-160: 383 MB here against 213
# MB on a real GPU); headless, the same game with no renderer, is the RAM
# the game itself needs. The software-rendered RAM is reported, not gated.
if ! awk -v s="$MAX_S" '
    $1 == "warm" && $2 == "failed" { bad++ }
    $1 == "warm" && $2 ~ /^[0-9.]+$/ { n++; if ($2 + 0 > s + 0) bad++ }
    END { if (n == 0 || bad > 0) exit 1 }' "$out"; then
    echo "FAIL: warm $preset launch to driving over $MAX_S s (or no run)" | tee -a "$out"
    status=1
else
    echo "ok: warm $preset launch to driving within $MAX_S s" | tee -a "$out"
fi
if ! awk -v m="$MAX_MB" '
    $1 == "headless" && $2 ~ /^[0-9.]+$/ { n++; if ($5 + 0 > m + 0) bad++ }
    END { if (n == 0 || bad > 0) exit 1 }' "$out"; then
    echo "FAIL: $preset peak RAM (headless) over $MAX_MB MB (or no run)" | tee -a "$out"
    status=1
else
    echo "ok: $preset peak RAM (headless) within $MAX_MB MB" | tee -a "$out"
fi
[ -n "${xvfb_pid:-}" ] && kill "$xvfb_pid" 2>/dev/null
exit $status
