#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Writes state-hash sequences for a fixed set of runs, so CI can compare
# Windows and Linux bit for bit (D-149). Run from the repository root after
# `cargo build --release`. Usage: tools/cross_platform_hashes.sh OUT_DIR
set -euo pipefail
out=${1:?usage: cross_platform_hashes.sh OUT_DIR}
mkdir -p "$out"
sim=target/release/qts-sim
[ -x "$sim.exe" ] && sim=$sim.exe

cars="coupe_kestrel_rc hatch_tern_gt hatch_tern_gt_lsd sedan_halden_e4"
tracks="autocross_lot brackenfold_hill gravel_stage harrow_drift_park ridgeline_circuit test_track"

# Every car on every track: random inputs, then the path follower. A hash
# every 100 ticks (0.1 s); 60 s each.
for car in $cars; do
  for track in $tracks; do
    "$sim" run --car "$car" --track "$track" --driver erratic --seed 7 \
      --seconds 60 --hash-log "$out/erratic_${car}_${track}.txt" > /dev/null
    "$sim" run --car "$car" --track "$track" --driver path \
      --seconds 60 --hash-log "$out/path_${car}_${track}.txt" > /dev/null
  done
done

# The AI in both modes, recorded as replays (hash checkpoints inside), so a
# replay made on one system can be played back on the other.
"$sim" ai --car hatch_tern_gt --track ridgeline_circuit --laps 1 \
  --replay "$out/ai_grip_ridgeline.qtsr" > /dev/null
"$sim" ai --car coupe_kestrel_rc --track harrow_drift_park --mode drift \
  --laps 1 --setup safe --replay "$out/ai_drift_harrow.qtsr" > /dev/null
"$sim" ai --car coupe_kestrel_rc --track brackenfold_hill --mode drift \
  --laps 1 --setup safe --replay "$out/ai_drift_brackenfold.qtsr" > /dev/null

ls "$out" | wc -l
