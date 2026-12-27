<!-- SPDX-License-Identifier: Apache-2.0 -->
# Status

Current state of the project. "Verified" below means it was run on the development machine (Windows 11, Rust 1.100 with
the GNU toolchain, Godot 4.7.2) and observed to work. Anything not verified
says so.

## Summary

| Area | State |
| --- | --- |
| Workspace builds with one command on Windows | Verified (`tools\build.ps1`, GNU toolchain) |
| Test suite | 242 tests pass in release |
| Headless sim runs and replays exactly | Verified |
| All cars drivable on all four tracks | Verified with scripted drivers and the front-end smoke test |
| Front end renders, HUD and overlay work | Verified by screenshots |
| Force-feedback output to a wheel | Verified on a Fanatec CSL Elite with `qts-sim ffb-test`: device opens, torque moves the wheel, sign is correct |
| Driving with a wheel in the front end | Driven by the project owner on a Fanatec CSL Elite; force feedback works. Preset still untuned |
| Keyboard, gamepad and wheel input in the front end | Wheel driven by the project owner; keyboard and gamepad not checked by a person |
| CI | **Runs green** on every push to main: format, lint, release build, the whole test suite and the validation report, on Windows (MSVC) and Linux |
| MSVC build on Windows | Verified on CI (the development machine uses the GNU toolchain) |
| Linux | Built and tested on CI; the front end and force feedback are not tried on Linux |
| Release package | `toolspackage.ps1` makes a release export (129 MB, 42 MB zipped); `--self-test` drives it from a copy outside the repository |
| Realism | **Not claimed.** Every parameter is a placeholder |

The original definition of done is met: the project owner has driven it
with a wheel and force feedback, and all tests pass on CI. What a player
sees in the demo is described in `DEMO.md`.

## Current state (2026-12-27)

Done and green on CI through D-170: startup gate (D-160), export audit and
zip budget (D-163), tick-time budget (D-164), tyre rig and tyre page
(D-165), drift FFB pass (D-166), verified time-trial records (D-167),
computer difficulty with human mistakes (D-168), drift school (D-169) and
gravel validation (D-170). None of D-160 to D-170 has been tried by a
person at the wheel.

Open bugs and notes:

- **Minimum-spec bench kit (D-203).** `tools\minspec_kit.ps1` makes
  `out\QuickTurnSim_MinSpecBench.zip`: one double-click on a low-end PC
  (hardware, four 60 s bench runs, one results zip);
  `tools\minspec_results.py` reads it. Waiting on a real low-end PC: the
  store's minimum CPU and GPU lines stay estimates until then.
- **Guided input delay test (D-207).** Drive menu, Input delay test: about
  two minutes weaving on the open test track, 50 s on the per-frame path and
  50 s with steering also read on the physics thread, then one file
  (`input_delay/input_delay_<time>.txt`) with both paths' timings, the
  per-frame path's whole lag behind the direct read, and the setup. Checked
  here with the computer driving and a stand-in device; not yet run on the
  CSL Elite.
- **Picking a wheel no longer pauses (D-206).** DirectInput's device
  listing (about 260 ms here) ran on the physics thread when a wheel was
  opened and on the main thread for the menu's list. Opening now runs on a
  worker thread and the list is read in the background. Measured with a
  stand-in that does the same listing (no real wheel opened): the
  simulation stood still 533 to 567 ms and the worst frame was 259 to
  287 ms; now 0 ms and 17 ms. Not yet tried on the CSL Elite itself.
- **Tyre heat by class (D-205).** Only summer road tyres ship (no
  semi-slick or drift tyre). Their curve is Goodyear's 30 to 70 C data;
  below 30 C and the 0.85 floor are UNVERIFIED, the fade above 70 C is from
  a drift car's tyre (`docs/TYRE_HEAT.md`). Every car: 0.90 of its 30 C
  grip at 70 C, 0.99 at 20 C, 0.77 at 100 C.
- **Track limits by the tyre's edge (D-204).** A wheel was off once its
  centre crossed the limit; now only once its whole tread has. A car with
  its wheel centres just beyond Ridgeline's white line or kerb, inner tyre
  edges still on them, keeps its lap. Replays (format 4) and records
  (version 2) carry the rule; older ones are judged by wheel centres, as
  they were recorded.
- **Practice save points (D-202).** B keeps the car's whole state (tyre
  temperatures and wear included), Backspace puts it back; bindable to
  wheel buttons. After a restore the session keeps no records or ghosts,
  and its replay restarts from the restored state. One point, in memory.
- **Blind FFB A/B test (D-201).** Drive menu, CSL Elite presets: six
  blind pairs (preset against one change) on a fixed route, picks and each
  run's clipping logged to `ffb_ab\`; `tools\ffb_ab_propose.py` proposes
  values. The presets are unchanged until the test is run on the wheel
  (`docs/FFB_AB_TEST.md`).
- **Heavy rim hands-off (D-191), open.** With the CSL Elite's estimated
  rim (0.02 kg.m2) the wheel let go settles everywhere tested. A heavier
  rim (0.05) can still swing on a straight at 90 to 125 km/h (9 of 36
  cases). The real rim's inertia is not known; an F5 log of a hands-off
  release on the wheel would settle both.

- **Uncapped hang (D-186, D-193): the driver, open.** With vsync off at
  about 300 fps, a render bench can freeze for good: Godot waits forever in
  `vkWaitForFences` for a GPU fence NVIDIA's driver (621.01, RTX 3060) never
  signals. About half of today's uncapped full laps; 0 of 8 with vsync on,
  the players' default. Not NVIDIA's present layer, not OBS's hook, not the
  game's code. A newer driver is untried. Players who turn vsync off can
  hit it. `bench_check.ps1` saves a stalled run's stacks and repeats it.
- **Loading no longer freezes VR (D-195).** Starting a drive held one
  frame for about a second (91 to 95 frames missed at 90 Hz). The load is
  now built in 4 ms slices on the main thread in a headset (the core cannot
  be called from another thread; 25 ms slices on a screen; CI's warm launch
  3.0 to 3.4 s, was 2.3 to 2.6); longest gap 32 ms on Ridgeline (3 to 9 frames
  missed), 50 to 55 ms on Harrow in the exported demo. Open: the menu
  backdrop at launch still takes one long frame, a drive started the
  instant the menu shows one of about 200 ms; no headset tested.
- **Demo: free test drive of every car on every track (D-200).** Time
  trial and drift school, saves in their own folder. The car packs no
  longer repeat the game's shader cache, so the demo and the full game are
  each 25.4 MB zipped (were 31.7 and 35.9 MB).
- **Steam Coming Soon kit (D-199).** `store/`: short description, About
  text, features, system requirements from D-187/D-192 (each line measured
  or estimate), five photo-mode screenshots, a 38 s trailer from the
  trailer director, and a checklist. Nothing uploaded; capsule art and logo
  are the owner's.
- **Performance overlay and report (D-198).** F6: frame-time graph, 1 %
  low, render CPU and GPU time, physics step, RAM and VRAM; 0.02 ms a frame
  measured. Shift+F6 saves a 60 s report (frame times, spikes, settings,
  hardware) to the save folder's `perf/`. In the demo too;
  `tests/perf_report.gd` checks it in CI.
- **Drift setup sheet for the Kestrel RC (D-197).** A "Drift sheet" view in
  the garage: camber, caster, toe, Ackermann, diff, pressures, springs and
  dampers limited to sourced FC drift-build ranges (docs/SETUP.md), and
  seven presets. `tests/drift_sheet.rs` checks each preset moves the steady
  drift angle the way it says (held on a 20 m circle at 36 km/h, compared
  through rear wheelspin). Effects are small, up to a quarter degree.
- **Surface texture through the wheel (D-196).** Kerb rumble at the rate
  the ridges pass, stronger higher up the kerb's profile; rumble on gravel,
  dirt and grass; tarmac carries only its fine road detail. One Road feel
  slider (0 to 2) on the CSL Elite presets scales it all. Texture sits
  under the soft-clip knee, so a lap clips the same at every road feel
  (0.02 % Ridgeline, 0.07 % gravel stage; `tests/ffb_surface_texture.rs`).
  Not felt on the wheel yet.
- **Tyre transients tested (D-194).** `tests/tyre_transient.rs` checks
  every tyre's relaxation length (0.41 to 0.44 m, about 1.3 wheel radii),
  its change with load and pressure against a measured 225/50 R17, load
  sensitivity against Milliken and combined slip; two bounds are marked
  ASSUMPTION (no published data found). Players' notes:
  `docs/PHYSICS_NOTES.md`.
- **Shaders baked (D-193).** Exports carry compiled shaders: a fully cold
  first launch of the demo 5.72 to 6.19 s before, 5.41 to 5.55 s after
  (warm 3.35 to 3.57 s; D-190's 7.5 s was an editor run). The demo download
  grew by about 10 MB; with the current slimmed runtime the demo is 31.7 MB
  and the full game 35.9 MB (D-195 corrected D-193's figures, which came
  from an out-of-date local runtime without XR).

- **Input leak from other controllers: fixed in D-171.** Controls are
  bound to one device by GUID and unbound devices are not read; Settings
  has a live-inputs page per device. Checked with simulated devices only,
  not on the attached wheel and pedals.
- **Wheel base reporting all zeros: guarded in D-173.** The CSL Elite here
  read 0.000 on every axis, which the calibration made half throttle and
  half clutch; such a device's pedals now read as released, with a HUD
  warning. Not yet tried with the base awake.
- **Hot-plug (D-182):** a bound wheel or pedal set that disconnects or
  goes silent mid-drive pauses the session with a banner; nothing it held
  (nor a gamepad) presses throttle or clutch meanwhile; it is bound again
  by GUID when it returns, and any wheel or pad button resumes. Tested
  with simulated devices, not a real cable pulled.
- **Drift school thresholds loosened in D-171** (figure-8 window 2.5 s,
  donut 15 to 50 degrees). Still guesses; not tried by a person.
- Coasting drag on gravel is an unvalidated placeholder.
- The time-trial Records screen was not checked by eye.
- The gravel change's tick time had no clean A/B (82 to 84 us against 80
  to 82 us earlier the same day, inside the gate).

Harrow's backdrop (D-174), render bench on Low, RTX 3060, uncapped,
without / with: mean frame 2.23 / 2.23 ms, 1 % low 4.11 / 4.04 ms, GPU
0.54 / 0.70 ms, video memory 122 / 124 MB (driver 288 / 300 MB), zip about
+12 KB. Size budget is now the whole game under 10 GB (D-172).

Ground textures (D-180): each surface has its own generated texture and
normal map, sampled at two scales against tiling, with broad patches;
gravel reads as stones. Low on Harrow, plain / new: mean frame 2.24 /
2.27 ms, GPU 0.70 / 0.83 ms, video memory 124 / 128 MB; no download
added. `-- --plain-ground` for the A/B. Looks set by eye.

Harrow from the cockpit (D-181): mounds behind the barriers (real ground
in the core, from 32 m off the line), tyre walls in the corners, numbered
marshal posts, boards for made-up firms, grass tufts, a varied verge
worn along the road edge, kerb wear and a darker rubbered-in line. Low,
without / with: mean frame 2.32 / 2.37 ms (+2 %), GPU 0.84 / 0.92 ms,
video memory 128 / 140 MB by Godot's count, 300 / 364 MB by the driver's
(one new 64 MB block of driver memory, exactly the budget). `--
--no-trackside` for the A/B.

| | before | after |
| --- | --- | --- |
| T2, 300 m | ![](docs/screens/harrow_cockpit_0300m_before.jpg) | ![](docs/screens/harrow_cockpit_0300m_after.jpg) |
| T4 hairpin, 525 m | ![](docs/screens/harrow_cockpit_0525m_before.jpg) | ![](docs/screens/harrow_cockpit_0525m_after.jpg) |
| back straight, 1100 m | ![](docs/screens/harrow_cockpit_1100m_before.jpg) | ![](docs/screens/harrow_cockpit_1100m_after.jpg) |

Setup screen (D-175): an effect line under every setting, Copy/Paste setup
as a code under 200 characters with a version and car check, and Drift
Beginner and Drift Pro for the Kestrel RC (the computer laps Harrow clean
on both; amounts UNVERIFIED).

VR (D-176): `-- --vr` starts the cockpit view in OpenXR with the HUD on a
panel in the car. Built and its no-headset fallback checked; frame time
per eye and 90 Hz on the 3060 not yet measured (no headset connected).
Size: the OpenXR module and 3D physics in the release template add 1.4 MB
to the Windows demo download (20.5 to 21.9 MB) and 3.9 MB installed (51.8
to 55.7 MB), from CI's package step.

Menus in VR and on wheel buttons (D-183): the pause menu has Force
feedback (live strength and the preset's sliders), Live inputs per device
and Car setup pages. In VR every menu goes on a panel in front of the
wheel; Pause and Menu up/down/left/right/select/back can be bound to wheel
buttons. Checked with a simulated wheel and the no-headset fallback here;
not yet seen in a headset.

Bench spikes (D-184): the render bench logs what each slow frame did.
Ten Low laps each way: 1% low 3.85 to 4.91 ms (median 4.28) with the
ground textures, 4.07 to 5.64 (median 4.53) without, so D-180 was not
the stutter. Slow frames are the whole main thread running 2 to 3 times
slower for about 30 ms; nothing of ours found. `bench_check.ps1 -Runs N`
puts the spread in the CI summary.

Frame-time slowdown (D-186): most of the "20 %" was D-184's own spike log,
now off unless `--bench-spikes`. Bisected commit by commit
(`tools/bench_bisect.ps1`): the code added 0.25 ms of mean frame on Low
from D-170 to D-185 (D-171, D-175, D-181, D-182, D-183); the input
reader's device lookups, now once per pass, win back 0.06. Timer
resolution and power plan: no effect. New 5-run baseline, screen on: Low
1% low 3.90 ms (+9 % on 2026-11-27), High 5.15 ms (+15 %, the Harrow
detail's GPU cost, accepted).

Minimum-spec bench and draft requirements (D-187):
`tools\lowend_bench.ps1 -MinSpec` holds the game to 4 cores and then 2,
Low at 1280x720 capped at 60 fps, on Harrow and Brackenfold Hill
(`--bench-track=ID`), and reports frames that miss the cap and the main
thread's CPU time per frame. Measured on the Ryzen 5 5600X and RTX 3060:
every run held 60 fps (worst frame 17.45 ms), main thread 3.4 to 4.1 ms a
frame (99th percentile 5.3 to 6.1 ms), RAM peak 0.66 to 0.75 GB, video
memory 273 to 349 MB; 2 cores did no worse than 4. Draft for the Steam page
(detail in `docs/STORE_PAGE.md`):

| | Minimum | Recommended |
| --- | --- | --- |
| Target | Very Low, 720p, about 45 fps [estimate] | Medium, 1080p, about 60 fps [estimate] |
| OS | Windows 10 64-bit [estimate: only Windows 11 run] | Windows 10/11 64-bit |
| CPU | 4 threads, Core i3-6100 / Ryzen 3 1200 class [estimate, bounded by measurement: 2 cores slowed to 0.35 of full speed held 60 fps at Low, D-192] | 6 threads, Ryzen 5 2600 / Core i5-8400 class [estimate] |
| RAM | 4 GB [peak 0.75 GB measured] | 8 GB |
| GPU | OpenGL 3.3, 1 GB, Intel UHD 620 class [estimate from a throttled RTX 3060, D-148] | Vulkan 1.3, 2 GB, GTX 1050 Ti / RX 570 class [estimate, D-148] |
| Storage | 100 MB [71.1 MB install measured, D-195] | 100 MB |

Nothing here has run on a real low-end PC; the CPU and GPU lines are
scaled from one fast machine.

Slow-CPU min-spec runs (D-192): `-MinSpec -ClockPercent 50` (or 30) also
caps the CPU clock through the power plan and puts the plan back after.
At 50 % the 5600X ran at 1.79 GHz; 30 % reached only 1.68 GHz, the CPU's
floor (a busy loop at 0.37 and 0.35 of full speed). Every run, on 2 or 4
cores, on Harrow and Brackenfold Hill, held 60 fps at Low 720p: 5 frames
over 17.7 ms in 40,260 (worst 31.8 ms), main thread 99th percentile 10.1
to 11.7 ms of 16.7. That is slower than the minimum CPUs (about 0.55 to
0.65 of a 5600X core, estimate), but the slowed chip keeps its large cache,
so the minimum line stays an estimate bounded by this measurement.

Surface grip sanity (D-188): every tyre's peak friction on every surface
sits in a range with a source or a marked guess (`tests/surface_grip.rs`),
and on a flat world of each surface no car beats tarmac on a skidpad,
braking or pulling away. One fix: the dirt verge's plough made locked
wheels stop at 0.77 g, harder than gravel; lowered, now 0.67 g.

Drift FFB past 20 degrees (D-189): on the CSL Elite Drift preset, through
the drift school figure-8, the wheel pulls toward counter-steer 98 to 99 %
of the time past 20 degrees of rear slip and clips 1.4 % of the time;
let go in a slide, it reaches a third of opposite lock in 0.31 to 0.46 s.
The tyre's own trail is about zero past 20 degrees, as published. The F4
meter and the drift school show the share clipped per drill. The settling
left open here is fixed by D-191.

Hands-off swing (D-191): let go of the wheel above about 50 km/h, the rim
used to swing lock to lock for good, and after a caught slide it kept
swinging. Cause: the torsion bar was a filter that delayed the centring
torque by about 30 ms; FFB latency was not the driver. The rack side is now
a light, damped mass behind the bar (damping 0.82 N.m.s/rad, inside the
published range). With the estimated rim, release on a straight settles in
0.25 to 2.00 s (before: 28 of 36 cases never settled), and after a caught
slide there are 2 swings, then the rim is still (before: 16, still swinging).
CI test `ffb_settle.rs` with a simulated wheel. The drift snap and figure-8
clipping are unchanged; kerbs come through harder than before.

Offline demo (D-190): Harrow and Brackenfold Hill, the Kestrel RC and the
Tern GT, time trial and drift school; no championship, no computer car, no
links out. Saves go to its own `Quick Turn Sim Demo` folder. 39.5 MB
download, 109.3 MB installed with the stock runtime, launch to driving
2.7 to 3.3 s. CI uploads it as `windows-demo`.

Drift damage (D-185): on drift tracks a hit above 2.7 m/s near a wheel
bends that corner's toe and camber (guessed amounts, capped at 2 and 3
degrees); it pulls the steering, shows on the HUD and in Car setup, and
restart repairs it. Drive-menu switch, on by default. Not yet tried by a
driver.

Tick-time gate per CPU model (D-177): GitHub's runners come in two CPU
models that differ by about a fifth relative to the calibration, which
failed D-171 and D-173 with no change to the tick. The gate now keeps a set
per model and logs the model.

## What works

### Simulation core
- Fixed-step simulation at a configurable rate (1000 Hz default) as a pure
  function of state, input and tick.
- Snapshot and restore of the complete state, with a 64-bit hash taken over
  the same bytes.
- Input recording and exact replay, with hash checkpoints and detection of
  the first diverging tick. Replays refuse to run against changed data.
- Determinism on one build: identical hash sequences for identical inputs,
  tested for every car on every track. Transcendental math is computed in
  software, so a replay recorded in the game reproduces in the command-line
  tool and in playback (D-066). Across operating systems: likely, untested.
- Ten-minute soak with erratic inputs for four car and track combinations:
  no non-finite values and no runaway states.
- **Drift coach on spins** (D-127): names the likely cause from the
  judge's samples (full lock, a throttle rise of half the pedal in 0.2 s,
  or the rear past the limit) and the rear grip the setup gives away
  against the car's safe drift baseline. Thresholds are the project's own,
  unverified. Safe drift baseline in the garage for the Kestrel RC.
- **Computer driver** (D-122): drives through the player's inputs with no
  assists (own clutch, sequential shifts, handbrake). Grip laps of
  Ridgeline at a chosen pace (Tern GT: 2:03.1 at pace 0.6, 1:46.7 at 0.9,
  every lap inside the limits). Clean judged drift laps of Harrow in the
  Kestrel RC (D-126): scores 27 to 31, 1:46 to 1:48 a lap at pace 0.9, no
  tyres off, spins or opposite drifts. Drives the render bench's Harrow lap, and can
  run as a second car (opponent or tandem lead, no contact) from the menu.
  `qts-sim ai --car ID --track ID [--mode grip|drift] [--pace P]`.

### Vehicle
- Sprung body and four unsprung masses solved together each tick. Load
  transfer under braking and cornering matches the textbook figures within
  5 to 6 percent in tests.
- Springs, dampers, anti-roll bars, travel stops, camber and toe, roll-centre
  and anti-pitch geometry, Ackermann steering, steering compliance.
- Raw steering torque from tire forces about the kingpin axes.
- Brakes with bias, handbrake and a simple anti-lock controller.
- Traction control on all three cars (D-054): one torque fraction for the
  whole car, with a switch in the menu (D-063).
- Drag and lift.
- Engine, clutch, six-speed manual gearbox, open or limited-slip
  differential, with optional automatic clutch and gear selection.
- Dual-motor electric all-wheel drive with power limits, a battery energy
  account, lift-off regeneration and regeneration blended with the friction
  brakes.
- Energy checks: an undamped, frictionless car conserves energy without
  drift; a passive car never gains energy; electric drive energy balances
  against the battery.

### Tires
- Magic Formula subset (pure and combined slip, aligning moment, camber,
  load sensitivity, pressure terms), matching an independent implementation
  to ten significant figures.
- Relaxation-length transient that also holds the car at standstill.
- Surface, core, carcass and gas temperatures, with a grip window and
  pressure following gas temperature. Heat is conserved in the closed test.
- Per-surface parameters. Tarmac, gravel, verge and kerb exist.

### Force feedback
- Pipeline with gain, low-pass, slew limit, damping, friction, inertia,
  road-detail and kerb channels and a soft clip, all unit tested.
- Pre-filter and post-filter signals logged to telemetry.
- DirectInput backend: compiles, enumerates devices, structure sizes match
  the DirectInput ABI, errors are reported. A test torque on a Fanatec CSL
  Elite moved the wheel in the commanded direction, and the project owner
  has driven with it.
- Differential: open, clutch-pack (preload, power and coast ramp angles)
  or locked, in the garage for engine cars (D-084).
- Steering lock and ratio from the comparable cars' published turns and
  turning circles; the wheel's rotation matched one to one to the car with
  a firm soft-lock wall at full lock (D-083).
- Force feedback in N·m (D-079): wheel-base models with sourced peak
  torque (CSL Elite unverified), gain as wheel N·m per column N·m, default
  gain derived from measured column torque (`qts-sim ffb-gain`).
- Tuning tools (D-069): live meter (F4) of output against request, knee
  and full scale with the recent peak; minimum force for weak bases; a
  one-lap log of every pipeline stage (F5) and `qts-sim ffb-report`.
- Wheel, pedals and shifter can be read on the physics thread every tick
  (D-070): 0.09 ms from read to physics against 15.9 ms of hand-over at
  60 fps through Godot. Shared DirectInput access, so the same base can be
  pushed and read.

- **Slimmed runtime** (D-121): the demo ships a Godot runtime built
  without unused modules: 18.9 MB download, 48.9 MB installed (was 39.6
  and 110.7).
- **Clipping helper** (D-123): the F4 meter has a six-second graph of
  output against request, and K (or its button) sets the gain that keeps
  clipping under 2 % of the lap just driven.
- **First-run wheel setup** (D-131): the D-085 wizard now recognises the
  CSL Elite by name and loads its preset, checks the centre and pedals at
  rest (adding pedal deadzone only where needed), turns on rotation
  matched to the car, and runs a 20 s test drive whose clipping can lower
  the gain. Each FFB slider has a one-line explanation. Untested with a
  person at a real wheel.

- **Throttled-GPU benches** (D-148): with the RTX 3060 held to 405 MHz,
  Medium at 1080p ran 90 fps (1% low 69) with GTX 1050 Ti-like memory,
  and Very Low ran 248 fps (1% low 121) with integrated-GPU memory
  bandwidth. Both stand-ins are still faster than the real cards, so the
  store page's minimum (Very Low, UHD 620 class, about 35 to 50 fps) and
  recommended (Medium 1080p, 1050 Ti class, about 50 to 65 fps) are
  estimates scaled from them. The clocks were restored and checked.
- **Windows FFB heap corruption fixed** (D-147): the `qts-ffb` tests that
  sometimes died with 0xC0000374 on CI were several threads using
  DirectInput at once. Reproduced on a Windows runner (7 of 260 runs);
  with one process-wide lock it ran 0 of 600. The device release order
  was also corrected. A new test runs 50 FFB sessions in a row through
  the software unplug.
- **Brackenfold Hill in the demo and the championship** (D-146): the
  fourth championship event is a Kestrel RC tandem battle there by the
  D-142 rules, and the demo ships the track (about 14 KB). The computer
  chase car goes over the crests without touching the lead (0 touches,
  0 judged contacts in the test). The check drove the whole event in the
  game: your stand-in scored 30.9 and the computer 41.1.
- **Pace-matched computer per demo car** (D-153): the Tern GT laps within
  0.22 s of the target on Ridgeline and Harrow and touches the player in
  none of 20 side-by-side corners on either. The grip driver now lifts and
  catches a rear stepping out. **Kestrel RC raced** (D-154): threshold
  braking, steering capped at the fronts' peak slip and respect for hot
  rear tyres make it clean at all 22 table paces (101 of 102 in 0.01
  steps) with 0 side-by-side touches; pace matching uses only the range
  where its laps improve steadily (to 2:00.0 Ridgeline, 1:16.3 Harrow).
- **Wheel wizard** (D-159): now includes an H-pattern shifter step with a
  test-shift readout, and can be re-run from Settings; gamepad steering is
  limited near the grip limit at speed. Not tried on real hardware.
- **Gravel checked** (D-170, D-178): the Tern GT brakes on gravel at 0.47
  to 0.52 g with ABS on and 0.62 to 0.63 g with the wheels locked, both
  inside published loose-gravel figures, ABS the longer stop as on real
  gravel; turn-in 82 % of tarmac's; coasting drag unvalidated. Gravel lets the tyres sink
  2 cm and loose surfaces rumble through the wheel.
- **Drift school** (D-169): with the Kestrel RC selected, three skidpad
  drills (steady donut, figure-8, clutch kick) with live hints and a pass
  mark. Thresholds untested by a person.
- **Computer difficulty** (D-168): in the championship the computer aims at
  100 to 110 % of your best lap, with human mistakes (lock-ups, missed
  apexes, running wide, early lifts) that grow as it eases; within 1 % of
  the target at 100, 104 and 108 %.
- **CI budgets** (D-160, D-164), on the Linux runner: Very Low launch to
  driving 1.7 to 2.0 s warm, 2.2 s cold cache, 7.6 s with reads held to
  20 MB/s (gate 4 s warm); 102 MB peak RAM headless (gate 300 MB; 382 to
  415 MB with the runner's software renderer). Physics tick p50 / p99:
  Harrow grip 37 / 50 us, Harrow drift 39 / 51, Ridgeline grip 95 / 116,
  Brackenfold drift 66 / 80 (gate: p99 +10 % against a calibration
  workload timed in the same run).
- **Verified time trial** (D-167): each solo lap among your 10 best is
  kept as a ~32 KB record of its inputs; re-simulating it headless
  rejects an edited input or time. Local board on the title menu;
  docs/ONLINE_BOARD.md for a server.
- **Drift force feedback** (D-166): a `fanatec_csl_elite_drift` preset
  pulls toward counter-steer as the rear slides and lightens past the
  fronts' peak; the wheel follows a switch within 65 ms. Not tried on the
  wheel.
- **Tyre rig and page** (D-165): `qts-sim tyre-rig` sweeps each compound
  over slip, load, temperature and pressure to CSV and SVG; F11 shows the
  car's live curves with each wheel's operating point. Values placeholder.
- **Drift breakdown and zone ghosts** (D-162): entry speed, angles, line
  and transition after each zone; a ghost of the best run per zone.
- **FFB meter shows what you feel** (D-158): F4 now graphs steering,
  road texture and kerb/cue parts separately, and J sets the gain that puts
  a lap's peak at 90 % of the wheel's torque (0.906 measured).
- **Launch to driving** (D-157): 2.1 to 3.1 s on Very Low and 2.7 s on
  Medium (was 2.7 to 4.6 and 3.2 to 4.7), peak RAM 213 and 552 MB, on
  this PC's SSD. The menu's track backdrop now builds after the menu
  shows. HDD only estimated (3 to 30 s, most likely near the low end).
- **Grass verges and painted edge lines** (D-156): Ridgeline and Harrow
  sit in grass (0.45 of tarmac's grip, unverified) and Ridgeline has white
  edge lines (0.85, from pendulum tests). Off the road a full stop is
  4.45 m/s² against 9.34 on tarmac, with 60 times the steering texture.
  Tick time flat.
- **Force-feedback timing measured** (D-155): physics 1000 Hz; the CSL
  Elite preset sends 500 force commands a second, 1.10 ms mean from
  reading the controls to the command (2.16 ms worst). Above 360 Hz, so
  no separate thread; 1000 Hz would give 0.10 ms but is untested on the
  wheel. USB and the base's own delay are not measured. In CI.
- **Patch-friendly builds** (D-152): the same source builds the same
  bytes, and each car is its own pack, reused until its files change. A
  code change from D-150 to D-151 is a 3.25 MB update (4.80 before), a
  rebuild with no change 0 bytes. CI reports the update size from the
  previous commit (fixed 1 MiB blocks, an upper bound on Steam's).
- **Brake bias in the cockpit** (D-151): two assignable wheel buttons
  (or `.` and `,`) move 0.5 % of the brake torque between the axles per
  press, shown on the HUD; deterministic and stored in replays. A brake
  force limit and response curves for every pedal in the setup wizard.
  Defaults unverified; not yet tried on the wheel.
- **Drift tyre heat and wear** (D-145, D-150): `qts-sim tyre-log` drives
  the computer lap after lap and logs the rear tyres. On the Kestrel RC
  over 10 drift laps of Harrow the rear tread peaks at 115 to 158 C, and
  since D-150 grip fades lap by lap: mean rear grip 0.88, 0.78, 0.75,
  0.71 and on to 0.66 by lap 10, and two gentle laps bring it back to
  0.81. Above 70 C grip falls 0.42 % a degree, the slope a Stanford
  drift study fitted on a Supra, to a 0.60 floor (no source); plot in
  `docs/tyres/grip_vs_temperature.svg`. Drifting wears 0.8 to 0.9 % of the
  tread a lap, about 6 to 7 times grip driving. The after-lap panel
  shows the rear tyres. Unverified for our tyres.
- **Car-to-car contact** (D-144): your car and the computer's now touch.
  The bodies push apart through a soft spring at bumper height, so a
  hit rolls the body and goes through the tyres (no rigid stop), and
  replays store the push so they still reproduce. The computer racing
  you leaves a car's width, holds its side instead of turning in, and
  backs out of a corner it has lost: in 20 side-by-side corners on
  Ridgeline it touched 0 times, against 23 with that sense off. The
  contact values and racing margins are unverified.
- **Brackenfold Hill** (D-143): a new fictional drift course, 1.10 km of
  11 corners (26 to 48 m radius, longest straight 61 m) over 22 m of
  climb and drop, made by `tools/make_drift_track.py`. The computer
  drifts it cleanly (seven laps, 30 to 32 points).
- **Tandem battle** (D-142): run 1 you chase the computer, run 2 it
  chases you, both scored by the D-137 judge; the higher chase score wins,
  and a tie within 1 point runs both again. The computer chase car keeps
  its gap to you (on Harrow 1 contact against 15 at a fixed pace). The
  judging values are unverified.
- **Low-end and Linux** (D-141): at 1280x800 on 4 threads the RTX 3060
  runs Low at 430 fps and Very Low at 319 fps. A Linux build (demo 41.5 MB
  installed) runs in CI on software rendering (Low 9 fps, Very Low 13
  fps), and the Windows demo runs under Wine 10.0. Not run on a Steam
  Deck, under Proton, or with a slowed GPU.
- **Wheel disconnect** (D-140): a lost wheel stops the force at once,
  pauses (no tick runs on stale pedals) and shows a banner. It reconnects
  by itself with its preset and calibration, then waits for the player to
  resume. Tested through a software unplug, not a real cable.
- **Offline championship** (D-139): three events against the computer
  (Ridgeline race, Harrow race, Harrow tandem), 25/18 points, saved
  locally. The computer's pace is set on a slider or matched to your best
  lap through a measured pace table, which put its laps within 0.2 s of
  the target on the Tern GT. Offered for the cars it laps cleanly (the
  Tern GT and Tern GT LSD). The rule values are unverified.
- **Render bench for testers** (D-125): `Run render bench.bat` in a
  packaged build writes a results file (machine, frame times, 1 % lows)
  to send back; a low-end variant caps the 3D at 720p. Since D-128 it also
  records RAM and video memory.
- **Tandem scoring** (D-137): behind the computer's lead on a drift
  track, each zone scores proximity (50), angle (30) and line (20) against
  the lead, less 20 a contact, and 0 if the lead is lost (15 m for 1 s).
  Shown in the drift readout and after-lap panel. The weights are
  unverified; the lead now starts 10 m ahead.
- **Very Low preset** (D-136): Godot's OpenGL renderer for old or
  integrated GPUs (the game restarts itself to switch; Godot falls back to
  it where Vulkan will not start). On the RTX 3060 it is CPU-bound like Low
  (2.9 ms a frame against 2.2) with half the RAM. The store page's minimum
  and recommended specs are estimates scaled from that card.
- **FFB at the grip limit** (D-135): audited; the light-before-the-limit
  cue, scrub past the peak, rear breakaway and self-steer all come from the
  tyre model's kingpin moment, with no canned effects. Nothing was missing.
  `tests/ffb_harrow.rs` shows torque against front slip on Harrow.
- **Bench hang found** (D-138): NVIDIA's Vulkan present layer
  (`VK_LAYER_NV_present`, driver 621.01) stalled the GPU for good about
  every 15 to 20 minutes of uncapped High. The game turns that layer off for
  itself at startup; an hour then ran clean, where the control hung in
  156 s. Also fixed: starting a session left the previous one drawn (the
  bench's High ran on top of the Low scene). With vsync on (60 Hz), an
  hour with the layer kept on did not hang, so default play was likely
  rarely exposed. Pacing with the layer off matches it there: 1% low
  17.19 ms over 10 min, against 17.62 ms over an hour with it on.
- **Frame cap** (D-134): defaults to the monitor's refresh rate (or 60,
  120, 144, uncapped); physics is unaffected. Capped at 60, High uses about
  a quarter of the GPU's power of uncapped (36 W against 141 W). The bench
  hang (D-133) hit 1 of 4 uncapped Low-then-High runs and none of 3 capped
  or 3 High-alone runs; the cause was found in D-138.
- **Frame time check** (D-130): sessions compile their render pipelines
  while held at load (about 135 ms), which removed the freeze as the car
  appears. `tools\bench_check.ps1` fails on any frame over 50 ms after 5 s
  or a 1% low 15 % slower than the baseline; CI checks the committed
  reference run (RTX 3060, since D-138: Low 1% low 3.57 ms, High 4.46 ms).
- **Store page kit** (D-129): `tools\steam_kit.ps1` renders five 1920x1080
  screenshots and a 38 s 1080p60 trailer (Ridgeline hot lap, Harrow tandem)
  from replays of the computer driver; draft store text with every
  unmeasured claim marked in `docs/STORE_PAGE.md`. No capsule art yet.
  Replays draw tyre smoke since D-133, and the kit was re-rendered with it.
- **Medium preset and size** (D-132): Low uses FXAA and Medium (new) SMAA
  with light AO instead of MSAA; Medium at 1080p takes 562 MB of video
  memory by Windows' count (High 818), on the RTX 3060. Thin distant lines
  alias more than on High. The full game's store build is a 20.3 MB zip,
  51.1 MB installed since D-136 added OpenGL (`tools\package.ps1 -Ship`).
- **Memory budget** (D-128): `tools\memory_check.ps1` runs Harrow on High
  against `tools\memory_budget.txt`; CI runs it on SwiftShader (RAM 599 of
  680 MB, video memory 185 of 768 MB on the runner). On the RTX 3060: 674 MB of RAM and
  818 MB of video memory by Windows' count. Untested on any other card.

### Telemetry, import, validation
- Telemetry CSV with 116 documented channels; a test keeps the document and
  the code in step.
- Tire sanity plots for every tire file (`qts-sim tire-plots`) checked
  against published peak slip angle and load sensitivity, and combined
  slip inside the friction ellipse (D-086, D-087).
- Per-lap telemetry files and a two-lap comparison by distance with an SVG
  chart (`qts-sim lap-compare`, D-081).
- Logger CSV importer with column-mapping profiles and run summaries,
  tested against synthetic runs with known answers.
- Validation harness, five metrics per car, against published road-test
  figures of the closest real cars (D-077, `docs/VALIDATION_SOURCES.md`):

| Metric | Tern GT vs 2011 MINI Cooper S | error | Halden E4 vs Model 3 Performance | error | tolerance |
| --- | --- | --- | --- | --- | --- |
| Skidpad lateral | 0.935 g vs 0.87 | +7.4% | 0.940 g vs 0.96 | -2.1% | 10% |
| Braking | 60-0 mph: 33.8 m vs 34.6 | -2.2% | 70-0 mph: 45.6 m vs 44.8 | +1.8% | 10% |
| 0-60 mph | no rollout: 7.12 s vs 6.6 | +7.8% | 1 ft rollout: 2.84 s vs 3.1 | -8.4% | 10% |
| Top speed | 64.6 m/s vs 63.3 | +2.1% | 71.5 m/s vs 72.4 | -1.2% | 6% |
| Understeer gradient | 1.90 deg/g vs 2.5 (guess) | -23.9% | 1.85 deg/g vs 2.0 (guess) | -7.5% | 40% |

Since D-109 the runs start with the tires at 30 C, their new grip
optimum (they started at 60 C, the optimum when the harness was written).

These figures measure the comparable real cars, not ours, so they are
labelled estimated. The Tern GT has been based on the 2011 MINI Cooper S
three-door since D-093 (it was compared with the Golf GTI before); no
instrumented test of the 2011 hatch was found, so its targets come from
Edmunds tests of the same generation and the maker's figures. No
understeer data was found for either car.

### Front end
- First-run wheel and pedal wizard: steering axis, centre and rotation
  (from a quarter turn), pedals, brake curve and deadzones, FFB strength
  in N·m, saved as a profile per device (D-085). The hands-on steps are
  untried on hardware.
- Photo mode (F8, or O in a replay): paused free camera, field of view,
  depth of field, stills at up to 4x the window; a trailer director that
  renders a marked replay stretch to a PNG sequence with automatic cuts
  (D-082). Video encoding is left to ffmpeg.
- Title screen with the circuit flown over behind it; car and track
  selection with assists, wheel and preset; the last choices are
  remembered. Pause menu (resume, restart, end, quit) and end-of-session
  results with every counted lap, the best one and the replay (D-068).
- Settings screen (display, sound, view) and force-feedback adjustments
  saved per preset (D-052).
- Ghost of the best lap per car and track, saved between sessions (D-051).
  A live time difference to that lap is shown while driving (D-063).
- A run counts only if it passes every checkpoint in order with a plausible
  distance and time, and on Ridgeline never has all four tyres wholly
  beyond the road and kerbs (D-064, D-072; by the tread's edge since
  D-204, by the wheel centre before); a HUD warning shows the moment a lap
  is lost to track limits. Invalid saved ghosts are ignored.
- Garage (D-071): pressures, camber, toe, springs, dampers, bars, brake
  bias, limited-slip differential and gearing within club-car ranges,
  saved per car and track and stored in every replay and best lap.
- H-pattern shifter and analog clutch (D-073): each gate mapped on the
  Controls screen; without the clutch a gear grinds and stays out unless
  the revs match; the engine stalls, starts on the starter with the clutch
  down, and bump-starts. Sequential shifting remains.
- Clutch pedal with free travel, a bite zone (position and width set in
  the garage) and a free floor, drawn on the Controls screen from the
  physics (D-074). Peak engine speed and over-revs past the limiter are
  shown on the HUD; optional engine damage from over-revving, down to
  failure. Clutch shudder and gear grind reach the wheel as light FFB cues.
- The column's torsion bar is modelled: the driver feels its twist
  against a light, damped rack side (D-191; D-088 before). It passes
  steady load and takes the edge off kerb strikes (the largest cut to
  about three quarters).
- Steering system in the physics (D-075): speed-sensitive power assist
  with an on-centre zone, rack friction and inertia, gyroscopic moments of
  the front wheels and weight moments through caster and kingpin
  inclination; `qts-sim steering-compare` and
  `docs/img/steering_torque.svg` show column torque against speed before
  and after.
- Tire pressure rises with the inflation gas as the carcass heats and acts
  on stiffness, grip and relaxation length (tested, D-080); cold and hot
  pressure on the F1 overlay and in the garage.
- Brake disc temperature per wheel with fade, speed-dependent cooling and
  garage brake ducts; tire wear from sliding energy, lowering grip and
  thinning the tread (D-076). Both on the F1 overlay and in telemetry.
- Standalone release package via `tools/package.ps1` (D-053): 129 MB on
  disk, 42 MB zipped. Verified to start and drive (`--self-test`) from a
  copy outside the repository with Rust and Godot off the path; not yet
  tried on a second machine.
- Placeholder world built from track data: ground, surface regions, road
  strip, cones that tip when hit, timing gates, painted markers.
- Car models built in Blender by a script from each car's data file
  (`tools/make_car_models.ps1`, D-091), each styled after its type (small
  three-door, electric sport sedan, rear-drive coupe with pop-up lamps;
  D-092, D-094, D-095, D-112) with panel gaps, handles, grilles,
  lamps, spoilers, brake calipers; the generated low-poly body (D-055)
  remains for a car without a model. Chase and driver's-seat cameras.
- Track map with three modes (N), painted edge lines, distance boards
  before corners, worn-in rubber on an approximate fast line, tire marks
  left by the car while sliding, and trackside trees (D-056, D-059, D-061).
- Raised kerbs on every Ridgeline corner, solid for the tires, whose ramps
  and tapered ends tilt the contact so they push sideways (D-065, D-072); a
  generated sky with cloud, cascaded sun shadows, varied terrain colour
  and mown runoff.
- Solid trees and barriers (D-060, D-062): the car is stopped by them,
  with a thud and a force-feedback kick. A simple flat impact model with
  no damage. The kick has not been felt on a wheel.
- HUD: speed, gear, engine speed or battery, run timer, last and best time,
  cones. Debug overlay: per-wheel slip, slip angle, load, three
  temperatures, pressure and surface; steering torque; force-feedback
  signal and clipping; physics rate and scheduling jitter.
- Controls screen: assign and calibrate axes and buttons, force-feedback
  settings with live sliders.
- Every session is recorded; replays can be watched with trackside,
  chase, orbit and driver's-seat cameras, paused and scrubbed (D-067).
- Telemetry recording from the keyboard; F3 saves the replay so far.

### Content
- Kestrel RC, a fictional rear-drive rotary turbo coupe built as a drift
  car (based on the 1987 Mazda RX-7 Turbo II, D-111): 200 kW, coilovers,
  a 60 degree angle kit and a locked differential.
- Tern GT, a fictional small three-door turbocharged hatch (based on the
  2011 MINI Cooper S, D-093), with a limited-slip variant.
- Halden E4, a fictional dual-motor electric sedan.
- Lot Autocross (412 m cone course, 69 cones: slalom, sweeper, offset, hairpin), Proving Ground (timed
  quarter-mile strip, 30 m skidpad, kerb strip, gravel patch), Quarry Road
  Stage (1001 m, gravel changing to tarmac at 758 m), Ridgeline Circuit
  (fictional 2.85 km closed circuit, 38 m of elevation, banked corners),
  Harrow Drift Park (fictional 1.91 km drift course with linked corners, a
  hairpin, a carousel, paved run-off and painted clipping points, D-113).

## What is stubbed or missing

- **Networking**: types and traits only (`qts_core::net`). No netcode,
  matchmaking, ranking or anti-cheat, by design.
- **Torque vectoring**: the hook exists; the only strategy is a fixed
  front/rear split.
- **Elevation**: one path per track can carry an elevation and banking
  profile (D-049); only Ridgeline Circuit uses it. Each wheel sees the
  ground as a tilted plane, so sharp edges and kerbs as geometry are still
  missing. The terrain away from the road is a smooth interpolation, not a
  modelled landscape, and the drawn terrain sits 8 cm below the real one.
- **Linux force-feedback output**: none. The trait and the null device are
  there; a backend is not.
- **Cones** are detected and counted, not simulated as objects.
- **Impacts**: trees and barriers stop the car with a rigid impulse on the
  whole car. No damage, no deformation, nothing through the suspension.
- **Stability control**: none. Traction control is not per axle.
- **Engine damage**: over-revving only; no overheating, oil or
  mechanical wear. The damage and failure speeds are placeholders.
- **Steering rack as a dynamic part**: the rack follows the driver's
  angle exactly; friction and inertia are felt but do not move it.
- **Chassis flex, driveline compliance, gearbox efficiency, brake pad
  temperature and fluid boiling, wet surfaces, wind**: not modelled. Brake
  fade uses the disc temperature as one lumped mass.
- **Cross-platform determinism**: Windows and Linux release builds match
  bit for bit in CI (D-149); other CPUs, debug builds and the local GNU
  build are unchecked.
- **Steam**: nothing integrated; see `docs/STEAM.md`.
- **Audio**: synthesised placeholder loops for engine, motor, tires, road and wind (D-045). Not tuned by ear; no recorded samples.

## What is untuned

Everything numeric. In particular:

- **All car parameters**: class-typical placeholders. About 190 parameters per
  car with its tires and the surfaces, none measured
  (`qts-sim provenance --car <id>`).
- **Tire coefficients**: textbook-typical shapes, not fitted to any tire.
- **Gravel and verge surfaces**: a first-pass loose-surface model, marked
  `tuned = false`, flagged in the HUD while driving on it.
- **Thermal model**: order-of-magnitude heat capacities and conductances.
- **Force-feedback presets**, including the Fanatec CSL Elite one: written
  from the pipeline design and the published peak torque. Gain, filtering,
  the device update rate and the **output sign** are unverified.
- **Anti-lock controller, automatic clutch, automatic shift points**.
- **Keyboard steering and gamepad response curves** in the front end.
- **Validation driver models**: simple by design; the 0-60 figure in
  particular depends on the launch routine.

## Known issues and caveats

- Input read through Godot arrives once per frame and is ramped across the
  frame interval, adding up to one frame of latency. Controls assigned to
  be read on the physics thread avoid this; controls mapped before D-070
  need assigning once more for it.
- Replays and ghost laps recorded before the setup and track-limits
  changes still load; replays made before track limits report that they
  no longer reproduce from the start.
- Tire temperature follows one published tire (D-109): grip and cornering
  stiffness fall from cold to hot as Goodyear measured on a
  high-performance summer tire. Every tire file uses that curve, which is
  unverified for each of them.
- Debug and release builds are different builds: a replay recorded by one is
  not expected to match on the other, and the replay command warns about it.
- The `windows` crate is pinned to 0.58 because newer versions do not link
  on the GNU toolchain without extra tools (D-026).
- The binding library is about 25 MB because it contains the full
  generated Godot API.
- Commits were made with a repository-local git identity; change it with
  `git config user.name` and `user.email` if needed.

## Next things to do

1. **Retune the CSL Elite preset from the lap logs.** Three F5 logs of
   Ridgeline, then `qts-sim ffb-report`: set the gain so fast corners stop
   clipping and the fall in torque past the front tires' peak reaches the
   wheel. The steering model of D-075 sends less torque than the one
   the preset gain was set against, so expect the gain to go up.
2. **Measure the input delay on the wheel.** The guided test is ready
   (D-207, `docs/INPUT_DELAY_TEST.md`): Drive menu, Input delay test, about
   2 minutes, one file in `input_delay/` to send back.
3. **Measure understeer.** Neither published source gives an understeer
   gradient; a measured steady-state run (`docs/TELEMETRY_IMPORT.md`) or a
   magazine steering sweep would replace the two guessed targets.
4. **Pedals and shifter on hardware.** Set the bite point by feel on real
   pedals, try the H-pattern, stall and over-rev model on a real shifter,
   and set the shudder and grind cue strengths on the wheel.

After those: a Linux force-feedback backend and the first torque-vectoring
strategy.
