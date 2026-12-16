<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# Car setups

The garage changes a car from its data file within ranges a club-level car
of its class could be set to. A setup file lists only what was changed;
everything else stays as in `data/cars`. The code is
`crates/qts-sim/src/setup.rs`; the tests that each adjustment reaches the
physics are in `crates/qts-sim/tests/setup.rs`.

All ranges are **placeholders** chosen from general knowledge of road and
club-racing cars, not from measurement, like the car values they start
from.

| Adjustment | Range | Why this range |
| --- | --- | --- |
| Cold tire pressure, per axle | 150 to 300 kPa gauge (22 to 44 psi) | Road tires of this size run about 200 to 260 kPa; below 150 the bead and sidewall are at risk, above 300 is beyond any sensible road or track use |
| Camber, per axle | -4.0 to +0.5 deg | Strut cars with camber plates reach about -3.5; multi-link rears about -3; positive camber is rarely wanted |
| Toe per wheel, per axle | -0.5 to +0.5 deg | Ordinary alignment adjustment; beyond this tire wear makes it pointless |
| Front caster | 2 to 9 deg | Road cars run about 3 to 7; angle kits and adjustable top mounts reach the top of the range. The mechanical trail follows the caster (scaled by the change in its tangent) (D-197) |
| Ackermann | 0 (parallel steer) to 100 % of ideal | Adjustable knuckles of angle kits span parallel to near-full Ackermann (D-197) |
| Spring rate, per axle | 0.6 to 2.5 times the car's | Softer road springs to stiff coilovers for a street-legal car |
| Damper bump and rebound, per axle | 0.5 to 2 times the car's | The span of an adjustable damper's clicks |
| Anti-roll bar, per axle | 0 (disconnected) to 2.5 times the car's, at least 20 N/mm | Removed bar to an aftermarket adjustable bar |
| Brake bias to the front | 50 % to 85 % (or 5 % above the car's own, if higher) | Bias valve or balance bar adjustment; front-drive road cars run 75 to 80 % |
| Brake duct opening, per axle | 0 to 100 % | From no duct to a fully open cooling duct; a fully open duct doubles the speed-dependent disc cooling (placeholder) |
| Differential type | open, clutch pack, locked | An aftermarket clutch-pack unit or a competition spool can be fitted to an engine car (D-084) |
| Differential preload | 0 to 200 N.m | Spring preload of clutch-pack units; acts only with a clutch pack. The car's own value, 39 N.m, is sourced (D-107, docs/VALIDATION_SOURCES.md) |
| Differential power and coast ramp angles | 30 to 90 deg | Ramp angles clutch-type units are sold with; lower locks harder, 90 gives none (one-way on coast). Drexler's units come with 30 to 60 degree ramps; the car's own 40 / 50 is Drexler's basic position (D-107) |
| Clutch bite point | 30 % to 65 % of pedal travel | Cable or master-cylinder pushrod adjustment; road cars bite from just above to a little below mid-travel |
| Clutch bite zone width | 10 % to 40 % of pedal travel | A sharp competition clutch to a soft road clutch |
| Final drive | 0.85 to 1.15 times the car's | Alternative final-drive sets |
| Each gear ratio | 0.9 to 1.1 times the car's, each gear taller than the one below | Alternative gear sets |

The electric sedan has no gearbox or differential adjustment (one motor per axle, each with a fixed open differential); its motor
reduction gears are fixed.

## Real units and the setup sheet (D-107)

Every value is shown and stored in physical units: pressure in kPa (and
psi), camber and toe in degrees, springs in N/mm at the spring, dampers in
N·s/m at the damper, anti-roll bars in N/mm at the wheel (force per metre
of left-right travel difference), the differential in N·m and degrees.
Steps are fine enough to show the car's own values exactly: 0.1 N/mm for
springs and bars, 10 N·s/m for dampers, 1 N·m for preload.

Under "What it does" the garage shows what the setup means physically,
from the car with the setup applied (`setup_summary`):

- **Wheel rate:** spring rate times the motion ratio squared.
- **Ride frequency:** sqrt(wheel rate / corner sprung mass) / 2π.
- **Damping ratio:** damper rate times the motion ratio squared, over
  2 sqrt(wheel rate × corner sprung mass), in bump and in rebound.
- **Roll stiffness per axle:** (wheel rate / 2 + bar rate) × track²,
  and the share carried at the front.
- **Toe** as millimetres across the tire's outside diameter.
- **Differential locking** per N·m of input on each ramp.

**Export sheet** writes all of it to `sheets/` in the setup folder: every
adjustment with the car's own value beside any that are changed, the
summary, and then the setup's own `key = value` lines. Every other line
is a `#` comment, so a sheet is itself a setup file: **Load sheet...**
reads one back, checked against the car's ranges. `qts-sim setup-sheet
--car ID [--setup FILE] [--track ID]` prints the same sheet.

A setup travels with every recording. Replays store it in their header
(format version 2) and are rebuilt with it, so they reproduce exactly;
ghost laps store it so the HUD and results can say which setup the best
lap was driven with. Replays and ghosts from before setups read as the car
as delivered.

## Drift setup sheet (D-197)

The Kestrel RC has a drift setup sheet: the **Drift sheet** button in the
garage shows only the adjustments a drift build is set up with, in the
ranges real drift builds of its reference car (the second-generation rotary
coupe, FC, 1986 to 1992; see `docs/VALIDATION_SOURCES.md`) run, with the
source under each slider. It is a narrower view of the same garage: every
range must sit inside the garage's and hold the car's own value
(`DriftSheet::check`, tested). The data is
`data/setups/drift_sheet/coupe_kestrel_rc.toml`.

Toe in mm per side is turned into degrees across the 205/55 R16's 631 mm
outside diameter (1 mm = 0.091 deg).

| Adjustment | Sheet range | Source |
| --- | --- | --- |
| Front camber | -4.0 to -1.5 deg | The garage's limit of -4 (strut top mounts) inside FDF Mantis angle kit for the FC, camber optimised -3 to -6 ([listing](https://fiperformance.com/products/fdf-rx7-fc-mantis-angle-kit)); -1.5 on an FC street-drift car ([Rotary Car Club](https://www.rotarycarclub.com/rotary_forum/showthread.php?p=8494)) |
| Rear camber | -2.0 to 0 deg | FC factory rear range -2 to -0.3 ([HPAcademy, RX-7 worked example](https://www.hpacademy.com/courses/motorsport-wheel-alignment-fundamentals/mazda-rx7-worked-example-introduction)); drift rears near zero for drive ([MotoIQ, Basic Drift Chassis Setup part 3](https://motoiq.com/basic-drift-chassis-setup-part-3/3)) |
| Front caster | 4.0 to 7.25 deg | Wisefab's FD lock kit set to 4 +/- 0.3 ([Wisefab](https://usa.wisefab.com/mazda-rx-7-front-drift-angle-lock-kit)); 6 to 7.25 in HPAcademy's RX-7 example; about 6 on an FC (Rotary Car Club) |
| Front toe | -0.05 to +0.10 deg | HPAcademy's RX-7 example, 0.5 mm out to 1.1 mm in per side; Wisefab sets zero |
| Rear toe | 0 to +0.13 deg | FC factory up to 1.4 mm in per side (HPAcademy); never toe-out at the rear (MotoIQ) |
| Ackermann | 0 to 60 % | **ASSUMPTION** for the FC: FDF's FC kit has adjustable Ackermann but publishes no range; Wisefab kits tune toward positive or negative ([Wisefab on Ackermann](https://usa.wisefab.com/resources/everything-you-need-to-know-about-ackermann-in-drifting)); Turner's E36 angle kit spans 29 to 60 % of stock ([Turner](https://www.turnermotorsport.com/BMW-E90-Parts/c-877-bmw-steering-angle-kits)) |
| Differential type | clutch pack or locked | Drift FCs run a clutch-pack 2-way (Tomei, KAAZ and Cusco list FC units) or a welded or spool differential |
| Differential preload | 39 to 177 N.m | Cusco Type RS 2-way 4 to 6 kgf.m ([Cusco GR86/BRZ sheet](https://www.cusco.co.jp/en/images/20220902_GR86BRZ_LSD_4.8_5.1.PDF); the car's own 39 N.m, D-107) to Tomei Technical Trax 2-way for the FC3S, 15 to 18 kgf.m ([listing](https://www.vividracing.com/catalog/Tomei-T-Trax-2-Way-Limited-Slip-Differential-Mazda-RX-7-FC3S-86-92-p-153216.html)) |
| Ramp angles | 30 to 60 deg | Drexler units are sold with 30 to 60 deg ramps (D-107) |
| Tyre pressures | 170 to 275 kPa (25 to 40 psi) | Tire Rack's starting range 30 to 40 psi for a front-engined rear-drive car ([Tire Rack](https://www.tirerack.com/tires/tiretech/techpage.jsp?techid=58)); drifters start near 27.5 psi ([my350z.com](https://my350z.com/forum/drift/202460-tire-pressures-for-drifting.html)) |
| Front spring | 8 to 12 kgf/mm (78.5 to 117.7 N/mm) | Silver's NEOMAX FC3S coilovers, 8k front ([listing](https://www.urotuning.com/products/silvers-neomax-coilover-kit-mazda-rx7-fc3s-1987-1992-sm2012)); 12k on a 350Z drift setup ([SLR Speed](https://slrspeed.com/blogs/news/coilover-spring-rates-explained-what-s-best-for-drift-vs-grip)) |
| Rear spring | 5 to 8 kgf/mm (49.0 to 78.5 N/mm) | Silver's FC3S kit 6k rear; 5k (350Z) and 8k (E36) drift setups (SLR Speed) |
| Dampers, bump and rebound | 0.75 to 1.5 times the car's | **ASSUMPTION**: no FC damper figures in N.s/m are published. The spring range above needs 0.87 to 1.22 times the car's damping to keep the same share of critical; widened for an adjustable damper's clicks |

**Presets** start from the safe drift baseline (D-127) and say which way
they move the steady drift angle. `tests/drift_sheet.rs` checks each on a
20 m flat tarmac circle at 36 km/h, with a test driver that steers and
works the throttle like the computer drift driver. Each preset holds 25
degrees, and the rear wheelspin it needs is turned into the angle it would
hold on the baseline's wheelspin; see D-197 for how and the measured
angles.

| Preset | Changes | Expected |
| --- | --- | --- |
| Street coilovers 8k/6k | the car as built | no change |
| Drift coilovers 10k/8k | stiffer at both ends; the balance barely moves | no change (quicker in transitions) |
| Front-biased 12k/5k | stiff front, soft rear | less angle |
| Loose rear: 275 kPa | 40 psi rear | more angle |
| Planted rear: 180 kPa | 26 psi rear | less angle |
| Clutch-pack 2-way, light | clutch pack, 39 N.m, 45 deg ramps, in place of the locked differential | no change (locks under drift power; differs on entry and lift-off) |
| Rear camber -2.0 | the FC factory limit | less angle |
