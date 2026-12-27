<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# System requirements (for the Coming Soon page)

From the latest measured benches: the minimum-spec runs (D-187) and the
same runs on a slowed CPU (D-192). Every figure was measured on one PC, a
Ryzen 5 5600X with an RTX 3060 on Windows 11; nothing has run on a real
low-end PC yet. Each line says **measured** or **estimate**. Before the page
goes live, re-check against `docs/STORE_PAGE.md`, which has every bench in
full.

## Not yet measured on a low-end PC (D-203)

The minimum processor and graphics lines below are still bounds and
estimates from this one fast PC. The minimum-spec bench kit
(`tools\minspec_kit.ps1`, which makes `out\QuickTurnSim_MinSpecBench.zip`)
is one double-click on a real low-end or integrated-GPU PC; the results zip
it leaves is read by `py tools\minspec_results.py <zip>`. Replace these two
lines from that output only, naming the PC, and do not put the page live
before then. No figure on this page has changed since D-200: there are no
low-end results yet.

## As it goes on the page

| | Minimum | Recommended |
| --- | --- | --- |
| OS | Windows 10 64-bit | Windows 10/11 64-bit |
| Processor | 4 threads, Intel Core i3-6100 / AMD Ryzen 3 1200 class | 6 threads, AMD Ryzen 5 2600 / Intel Core i5-8400 class |
| Memory | 4 GB RAM | 8 GB RAM |
| Graphics | OpenGL 3.3, 1 GB (Intel UHD 620 class) | Vulkan 1.3, 2 GB (NVIDIA GTX 1050 Ti / AMD RX 570 class) |
| Storage | 100 MB available space | 100 MB available space |
| Additional notes | Very Low preset, 720p. Keyboard, gamepad or a DirectInput wheel | Medium preset, 1080p, 60 fps. A force-feedback wheel |

## Where each line comes from

| Line | Status | Basis |
| --- | --- | --- |
| Minimum processor | **measured as a bound** (D-192), the class itself an **estimate** | The 5600X slowed to 1.68 to 1.79 GHz (a busy loop at 0.35 to 0.37 of full speed) and held to 2 or 4 cores held 60 fps at Low 720p on Harrow and Brackenfold Hill: 5 frames over 17.7 ms in 40,260, main thread 7.2 to 8.2 ms a frame (99th percentile 10.1 to 11.7 ms) of the 16.7 ms budget. 2 cores did no worse than 4 (D-187). An i3-6100 or Ryzen 3 1200 has about 0.55 to 0.65 of a 5600X core's single-thread speed (estimate), faster than that test, but without its 32 MB cache |
| Recommended processor | **estimate** | Six threads leave room for the physics thread, the renderer and the audio |
| Minimum memory | **measured** peak, line rounded up | RAM peak 0.66 to 0.75 GB at Low 720p on 2 or 4 cores (D-187); Very Low 0.32 GB (D-136) |
| Recommended memory | **estimate** | Twice the minimum, for High and VR |
| Minimum graphics | **estimate** (D-148) | The RTX 3060 held to 405 MHz with integrated-GPU memory bandwidth ran Very Low at 248 fps; a UHD 620 has about a seventh of its shader throughput, so about 35 to 50 fps |
| Recommended graphics | **estimate** (D-148) | The same card as a GTX 1050 Ti stand-in ran Medium at 1080p at 90 fps (1 % low 69); the real card has about 0.7 of its shader throughput and half its bandwidth, so about 50 to 65 fps |
| Storage | **measured** install, line rounded up | 59.6 MB installed (D-200) |
| OS | **estimate** | Only Windows 11 has run on hardware; the Windows demo also runs under Wine on Linux (D-141, CI) |
