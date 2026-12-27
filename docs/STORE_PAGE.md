<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# Steam store page: draft text and the Coming Soon kit (D-129)

A draft, not published anywhere. Every claim is marked:

- **[measured]**: measured in this repository; the decision record says
  where.
- **[UNMEASURED]**: an estimate or a plan. It must be measured, or taken
  out, before the page goes live.

The physics is not calibrated against real cars (README, STATUS.md), so the
text never says "realistic" or "accurate".

## Short description (store capsule, at most 300 characters)

> A physics-first driving sim you buy once. Grip laps and judged drifting
> on fictional cars and tracks, a 1000 Hz simulation, force feedback from
> the tyre forces, and a 26 MB download. No subscription, no paid
> DLC: every update is free.

(234 characters. "A 26 MB download": the full game and the demo each zip to 25.4 MB, the baked shaders once in the game pack, not again in each car's (D-200) [measured: D-200, `tools\package.ps1 -Ship` and `-Demo` with CI's current slimmed runtime; Steam's own compression will differ somewhat].)

## About this game

### Buy once

One price gets you the whole game and everything added to it later:
every future car, every track, every update. No subscription. No paid
DLC, ever. If you want to support development, there is an optional
donation link; it unlocks nothing.

**Physics first.**
- The simulation runs at a fixed 1000 steps a second on its own thread
  **[measured: D-001, physics tick 44 to 46 us mean on an RTX 3060 machine,
  D-126]**.
- Tyres use a Magic Formula model with temperature and pressure. How the
  tyre force builds up, how it changes with load and pressure, and how
  braking takes away cornering grip are tested on every build against
  published tyre measurements **[measured: D-194, `tests/tyre_transient.rs`;
  what matches and what is still a guess: `docs/PHYSICS_NOTES.md`]**.
- Every replay re-simulates exactly from your inputs **[measured: replay
  checks report EXACT]**.

**Drift, judged.**
- Harrow Drift Park has painted clipping points.
- A judge scores line, angle and style corner by corner.
- A coach tells you where the points went and, when you spin, the likely
  reason.
- Run tandem behind a computer-driven lead car.

**Grip laps.**
- Ridgeline Circuit, a ghost of your best lap, and a corner-by-corner coach.
- Lap telemetry you can export and compare.

**Force feedback from the physics.**
- The steering torque comes from the tyre forces at the front axle, with a
  clipping meter and one-key gain.
- **[UNMEASURED]** The wheel presets have not been tried on a wheel yet
  (README: "Force feedback: before you drive with a wheel").

**Small and light.**
- The full game is a 25.4 MB download and 59.6 MB installed, and the demo
  (every car and track) the same **[measured: D-200, `tools\package.ps1 -Ship` and
  `-Demo` with CI's current slimmed runtime, shaders baked in; the download is the
  zip, and Steam's own compression will differ somewhat]**.
- Harrow on High at 1080p uses about 0.7 GB of RAM and 0.8 GB of video
  memory **[measured on an RTX 3060 only: D-128]**.

## System requirements (draft)

**An estimate (D-136) until it is run on real low-end hardware.** Every
figure was measured on one PC (Ryzen 5 5600X, RTX 3060, Windows 11); the
GPU lines are scaled from it by FP32 throughput, which is crude.

| | Minimum: Very Low (OpenGL), 720p, about 45 fps | Recommended: Medium (Vulkan), 1080p, about 60 fps | Status |
|---|---|---|---|
| OS | Windows 10 64-bit | Windows 10/11 64-bit | **[UNMEASURED]** only Windows 11 has been run on hardware. The Windows demo also runs under Wine 10.0 on Linux [measured: D-141, CI, software rendering]; Proton itself is **[UNMEASURED]** |
| CPU | 4 threads (Core i3-6100 / Ryzen 3 1200 class) | 6 threads (Ryzen 5 2600 / Core i5-8400 class) | **[measured, as a bound, D-192]** with the 5600X slowed to 1.68 to 1.79 GHz (a busy loop at 0.35 to 0.37 of full speed) and held to 2 or 4 cores, Low 720p capped at 60 held 60 fps on Harrow and Brackenfold Hill: 5 frames over 17.7 ms in 40,260, main thread 7.2 to 8.2 ms a frame (99th percentile 10.1 to 11.7 ms) of the 16.7 ms. The minimum CPUs have about 0.55 to 0.65 of a 5600X core's single-thread speed [estimate], faster than that test. **[ESTIMATE]**: the minimum line itself, because a slowed 5600X keeps its large cache and fast memory, and because Very Low on OpenGL costs the CPU about 0.7 ms a frame more than Low on Vulkan at full clock [measured, D-136], so about 2 ms more at that speed [estimate] |
| RAM | 4 GB | 8 GB | Peaks: Very Low 0.32 GB, Low 0.66 GB, High 0.67 GB [measured, D-128, D-136]; Low 720p on 2 or 4 cores 0.66 to 0.75 GB [measured, D-187] |
| GPU | OpenGL 3.3, 1 GB (Intel UHD 620 class) | Vulkan 1.3, 2 GB (GTX 1050 Ti / RX 570 class) | **[ESTIMATE]** from the RTX 3060 held to 405 MHz [measured, D-148, table below]. With integrated-GPU memory bandwidth, Very Low ran 248 fps (1% low 121 fps); a UHD 620 has about a seventh of that test's shader throughput, so about 35 to 50 fps [estimate]. In the GTX 1050 Ti stand-in, Medium at 1080p ran 90 fps (1% low 69 fps); the real card has about 0.7 of its shader throughput and half its memory bandwidth, so about 50 to 65 fps [estimate]. High has not been run throttled. Video memory by the driver: Very Low about 0.1 GB, Low 0.31 to 0.38 GB, Medium 0.56 to 0.63 GB [measured] |
| Storage | 100 MB | 100 MB | The full game installs in 71.1 MB [measured, D-195]; the line leaves room for settings, replays and updates |
| Input | Keyboard, gamepad or a DirectInput wheel | A force-feedback wheel | Wheels **[UNMEASURED]** on hardware |

### Minimum-spec bench kit (D-203)

`tools\minspec_kit.ps1` makes `out\QuickTurnSim_MinSpecBench.zip`: the
Windows demo and one `Run min-spec bench.bat`. On a real low-end or
integrated-GPU PC it records the hardware (no names or serials), runs the
render bench for 60 s each at Very Low (OpenGL) 720p on Harrow, Low 720p on
Harrow and on Brackenfold Hill, and Medium at the window size, and leaves
one `QTS_minspec_results_<date>.zip`. `py tools\minspec_results.py <zip>`
tabulates it. Checked end to end on the RTX 3060 PC with 10 s runs (all
four ran; not min-spec figures). **The minimum CPU and GPU lines above stay
[ESTIMATE] until a low-end PC's results come back**; then they change from
those results only.

### Low-end and Linux checks (D-141)

None of these is a real low-end PC or a Steam Deck. They bound the claims
above from two sides:

| Check | Result | Status |
|---|---|---|
| 1280x800 (Steam Deck size), held to 4 CPU threads, RTX 3060 | Low 430 fps mean, 1% low 233 fps, RAM 653 MB; Very Low 319 fps, 1% low 183 fps, RAM 310 MB; physics tick about 60 us | **[measured]** `tools\lowend_bench.ps1`. The CPU side of the minimum is met with room to spare; the GPU is not limited |
| The same, drawn by SwiftShader (software Vulkan) on those 4 threads | Low 1 fps | **[measured]** It runs with no GPU at all; far slower than any real GPU, so it bounds nothing |
| Linux build (demo), 4-thread CI runner, Mesa software rendering at 1280x800 | Low (lavapipe) 9 fps, Very Low (llvmpipe) 13 fps, physics 80 us | **[measured]** It runs on Linux; the frame rates are the software renderer's, not a GPU's |
| Linux build size | Demo installs in 41.5 MB, downloads in 16.9 MB | **[measured]** within the 56 MB install budget |
| Ryzen 5 5600X held to 4 cores (one thread each) and to 2, RTX 3060, Low at 1280x720 (3D at 896x504), capped at 60 fps, 90 s on Harrow and on Brackenfold Hill | Every run 60 fps with no frame over 17.7 ms (worst 17.45 ms); main-thread CPU per frame median 3.4 to 4.1 ms, 99th percentile 5.3 to 6.1 ms; RAM peak 0.66 to 0.75 GB; video memory 273 to 349 MB by the driver. 2 cores did no worse than 4 | **[measured]** `tools\lowend_bench.ps1 -MinSpec` (D-187). A 5600X core at full clock is not a slow core: this shows the thread count is enough, not the clock |
| The same with the CPU clock capped by the power plan (D-192): at 50 % it ran at 1.79 GHz; 30 % asked, 1.68 GHz reached (the CPU's floor). A busy loop ran at 0.37 and 0.35 of full speed | 50 %: every run 60 fps, 1% low 16.80 to 17.44 ms, 4 frames over 17.7 ms in 20,130 (worst 31.8 ms, 2 cores, Harrow), main thread median 7.2 to 8.2 ms, 99th percentile 10.1 to 11.7 ms, physics tick mean 109 to 160 us. 30 %: every run 60 fps, 1% low 16.92 to 17.01 ms, 1 frame over 17.7 ms in 20,130 (worst 18.1 ms), main thread median 7.5 to 8.1 ms, 99th percentile 10.9 to 11.7 ms, physics 124 to 168 us. RAM 0.66 to 0.74 GB. Full clock the same day: main thread median 3.9 to 4.2 ms, 99th 5.6 to 6.4 ms | **[measured]** `tools\lowend_bench.ps1 -MinSpec -ClockPercent 50` (and 30). A bound: the slowed 5600X keeps its 32 MB cache and its memory |
| Steam Deck | Expected to run the Linux build (x86_64, Vulkan) at Low | **[UNMEASURED]**: not run on a Deck. The GPU figures above are still scaled estimates |
| RTX 3060 held to 405 MHz, memory 5001 MHz (about 240 GB/s), 100 W, 4 CPU threads, 1920x1080 window: a GTX 1050 Ti stand-in that is still about 1.4 times its shader throughput and twice its bandwidth | Very Low (3D at 1344x756) 281 fps, 1% low 121 to 131 fps, RAM 0.34 GB. Low (1344x756) 190 fps, 1% low 140 fps, RAM 0.72 to 0.78 GB. Low with the 3D at 1920x1080: 162 fps, 1% low 124 fps. Medium (1920x1080) 90 to 96 fps, 1% low 69 to 85 fps, RAM 0.74 GB, video 0.56 to 0.63 GB | **[measured]** `tools\lowend_bench.ps1 -Throttle Gtx1050Ti -Matrix` (D-148) |
| The same with memory at 810 MHz (about 39 GB/s, like dual-channel DDR4 integrated graphics) | Very Low 248 fps, 1% low 119 to 121 fps; with the 3D at 1920x1080 200 fps, 1% low 117 fps. Low 143 to 145 fps, 1% low 115 fps; 3D at 1920x1080 108 fps, 1% low 88 fps. Medium 68 to 69 fps, 1% low 58 fps | **[measured]** `-Throttle Integrated` (D-148). Compute is still about seven times a UHD 620's, so this bounds bandwidth, not compute |

## Media

Made with `tools\steam_kit.ps1`, from in-game footage only (replays of the
computer driver drawn by the replay viewer).

| Asset | Size | What |
|---|---|---|
| `screenshots\screenshot_1_ridgeline.png` | 1920x1080 | Ridgeline hot lap, chase camera |
| `screenshots\screenshot_2_ridgeline.png` | 1920x1080 | Ridgeline from above |
| `screenshots\screenshot_3_harrow.png` | 1920x1080 | Harrow tandem, low behind the follower |
| `screenshots\screenshot_4_harrow.png` | 1920x1080 | Harrow tandem, trackside |
| `screenshots\screenshot_5_harrow.png` | 1920x1080 | Harrow tandem from above |
| `trailer_1080p60.mp4` | 1920x1080, 60 fps, 38 s, H.264 | Ridgeline hot lap (18 s), then Harrow in tandem (20 s) |

**Not made yet**, because they need artwork beyond in-game footage:
- the capsule images: header 920x430, small 462x174, main 1232x706 and
  vertical 748x896;
- the library assets;
- a logo.

**Footage notes:**
- **The tandem is two computer-driven laps:** a lead started 30 m ahead,
  as the game's tandem mode starts it, and a follower from the line. They
  run as separate sessions with no contact, as in the game.
- **Smoke:** the replay viewer draws tyre smoke as live driving does
  (D-133), so the trailer and screenshots show it.
- **No music or sound:** the trailer is silent.
