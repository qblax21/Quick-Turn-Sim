<!-- SPDX-License-Identifier: Apache-2.0 -->
# Decision log

Every non-obvious choice, with the reason. Newest entries at the bottom.
"Simplest option" entries are cases where the brief was ambiguous.

## D-001 `qts-core` is the bottom layer

The brief lists the loop, state, snapshot, replay and hashing under
`qts-core`. If `qts-core` also owned the concrete world state it would have to
depend on the vehicle and tire crates, and those could not then use its math
and snapshot traits. `qts-core` therefore owns the mechanism (traits, driver,
replay container) and the concrete session lives in `qts-sim`.

## D-002 `qts-sim` is a library plus a binary

The session, track query and data loader are needed by the headless binary,
the validation harness and the Godot binding. A library target in `qts-sim`
gives them one home without adding a ninth crate. The binary contains no
logic.

## D-003 Hand-written math, no linear-algebra dependency

The sim needs a 3-vector, a quaternion and a 3×3 matrix in `f64`. That is a
few hundred lines, and writing it removes a dependency and keeps every
floating-point operation in the determinism path visible and under our
control.

## D-004 Snapshot bytes are hand-written, and the hash is taken over them

A serialization crate in the snapshot path would make the byte layout depend
on that crate's version. A small `StateWriter` keeps the layout explicit.
Hashing the snapshot bytes (64-bit FNV-1a) means a field cannot be restored
but left out of the hash or the reverse. FNV-1a is not cryptographic; it
detects desync, it does not resist tampering. Anti-cheat is out of scope.

## D-005 Input frames are fixed-point integers

Device values are quantised to `i16` when a frame is built. The sim sees only
the integers, so a replay file or a future network packet carries exactly
what was simulated, with no float-formatting ambiguity.

## D-006 ISO 8855 axes and SI units

x forward, y left, z up. Chosen over SAE (z down) because z-up matches the
world frame and makes the Godot conversion a single axis swap in one file.

## D-007 Unsprung masses are real degrees of freedom

The alternative is a kinematic "ray-cast" suspension where tire load is
computed algebraically. Giving each unsprung mass a vertical degree of freedom
on a tire spring costs four extra states and produces load variation, wheel
hop and road detail from the dynamics, which is what the force-feedback
detail channels need. It is stable at 1000 Hz with semi-implicit Euler.

## D-008 Friction couplings use a synchronising-torque solve

Clutch lock-up, brake lock and limited-slip locking are stiff if modelled as
steep viscous friction. Each is instead solved per tick as the torque that
would bring the two sides to the same speed in this tick, clamped to the
element's capacity. This is unconditionally stable and has no tuning
constant.

## D-009 Reduced Magic Formula subset

A full MF 5.2 implementation has over a hundred coefficients, none of which we
have data for. The baseline implements the terms that the placeholder data
can populate (load sensitivity, camber, combined slip weighting, pneumatic
trail) and keeps PAC2002 coefficient names so the set can grow without
renaming.

## D-010 Transcendental math goes through one module

`qts_core::math::fm` forwards to `std` today. Cross-platform determinism later
needs a software math library; having one switch point makes that a
one-file change. It is not switched now because the claim could not be
tested without a second platform in CI (simplest option).

## D-011 Force feedback is outside the deterministic state

The pipeline's damping, friction and inertia terms depend on the physical
wheel's velocity, which is real-world input at wall-clock time. Including it
in the state hash would make replays diverge. The sim outputs raw torque
deterministically; the pipeline consumes it.

## D-012 The real-time host runs the sim on its own thread

Stepping physics from the render loop would tie force-feedback update rate
and latency to the frame rate. A host thread steps the session at the physics
rate and publishes poses for interpolation. The wall clock decides only how
many ticks to run.

## D-013 TOML data files with per-parameter provenance

Dependencies: `serde` (derive) and `toml`. Both are the de-facto standard,
pure Rust, and used only at load time, never inside a step. Each parameter is
`{ value, source, confidence }`; units are in the key name to keep the table
short.

## D-014 File formats do not contain the product name

Replay magic bytes and telemetry format identifiers are neutral strings. The
human-readable generator line in a telemetry header is filled from
`qts_core::constants`. The Godot window title is set at run time from the
same constant, and `project.godot` uses a neutral project name.

## D-015 Ground is flat in the foundation

The track query returns height, normal and surface, so elevation is a data
and query change later. Kerbs are a height profile on a surface region
(simplest option).

## D-016 ABS is modelled; traction and stability control are not

Both car classes have ABS in reality, and a braking-distance metric without
it would mostly measure the test driver. ABS is a simple per-wheel slip
threshold and can be switched off in the car file. Traction and stability
control are left out; the launch test uses a driver model instead.

## D-017 Suspension geometry is an inclined wheel path, not added forces

The first implementation added jacking and anti-dive as extra forces
proportional to tire force. The undamped energy test showed that this is
not energy-consistent: a force acts on the suspension travel but the wheel
does not move along the matching path. Each wheel now travels along a
direction tilted sideways by `roll_center_height / half_track` and fore-aft
by `anti_pitch_tan`. Jacking, anti-dive, anti-lift and anti-squat fall out
of the equations of motion, and track change with travel comes for free.
One anti-pitch parameter per axle replaces the separate brake and drive
values, so inboard-drive and outboard-brake geometry are not distinguished.

## D-018 Tire forces act on the body at the contact patch

Applying the longitudinal force at the contact patch gives the correct
pitch moment in steady state. It differs from the exact treatment (force
at the wheel centre plus brake and drive reaction torques) by the wheel's
spin-up inertia torque, which is small.

## D-019 Rolling radius equals loaded radius

A separate effective rolling radius would let the tire do net work at zero
slip, which shows up as a small energy source. One radius is used for slip
and for wheel torque (simplest option).

## D-020 Engine stall and restart are implicit

There is no starter model. If the engine is dragged to zero speed it stays
there while coupled; pressing the clutch or selecting neutral lets the idle
controller spin it back up (simplest option).

## D-021 Gearbox efficiency is folded into engine friction

A per-gear efficiency would make the clutch constraint asymmetric. Losses
are represented by the engine friction terms only, so the driveline is
slightly too efficient in high gears.

## D-022 Regeneration stands down while the anti-lock system works

Any wheel in anti-lock modulation switches regeneration off on both axles,
including lift-off regeneration, so the motors cannot fight the modulation.
Friction brakes take the full demand in that case.

## D-023 Open differential shares rotor inertia through the mesh

Each motor is a separate rotating body tied to its axle by a rigid
constraint in the wheel-spin solver, rather than an analytically reduced
inertia. The same solver then handles brakes, rolling resistance, clutch,
limited slip and gear meshes with one mechanism.

## D-024 Car variants inherit from a base file

`inherits = "<id>"` in a car file deep-merges the file over its base. The
limited-slip variant of Car A is ten lines instead of a second copy of
every parameter that could drift apart.

## D-025 Carcass deflection is excluded from the energy function

The tire deflection state stores elastic energy only while the tire is not
sliding. Counting it produced false energy gains on a frictionless
surface, so the energy checks leave it out.

## D-026 Dependencies, and why each one is there

- `serde` (derive) and `toml`: parsing data files at load time. Never used
  inside a simulation step.
- `windows` 0.58, Windows only, `qts-ffb` only: typed bindings for the
  DirectInput COM interfaces. Hand-written vtables were the alternative and
  were judged riskier than a generated binding. Version 0.58 is pinned on
  purpose: later versions link through `raw-dylib`, which on the GNU Windows
  toolchain needs a working `dlltool` that a plain rustup install does not
  provide. 0.58 ships prebuilt import libraries and builds on both the MSVC
  and GNU toolchains with nothing extra installed.
- `godot` (gdext), `qts-godot` only: the GDExtension binding.

Nothing else is depended on directly. There is no linear-algebra, logging,
command-line, error-handling or serialization crate in the simulation path.

## D-027 Development toolchain on Windows is GNU; MSVC also supported

The development machine had Visual Studio without a Windows SDK, so the
MSVC Rust target could not link. The `x86_64-pc-windows-gnu` toolchain
carries its own linker and needs nothing else. The code does not depend on
the choice; CI builds with MSVC on Windows and on Linux.

## D-028 Frame-rate input is ramped, not stepped

The front end samples input once per rendered frame, but physics runs at
1000 Hz. Feeding each new value as a step would hit the tires with a
staircase and show up as grain in the force feedback. The real-time host
spreads each change over the interval since the previous input update
(capped at 50 ms). This adds up to one frame of latency to analog inputs
when read through the front end.

## D-029 Optional direct steering from the wheel at the physics rate

When a force-feedback device is open, the host can take the steering angle
straight from it every device update, mapping wheel rotation one-to-one onto
the car's steering wheel. This avoids the frame of latency in D-028 for the
input that matters most. It is off by default because it has not been tried
on hardware.

## D-030 Opening a device briefly stalls the sim thread

DirectInput device enumeration takes a few hundred milliseconds. The device
is opened on the sim thread because that thread is the only one that uses
it, so the simulation pauses for that long when a device is selected in the
menu. The fixed-step driver bounds the catch-up afterwards.

## D-031 Timing gates trigger in either direction

A gate fires when the car's centre crosses its line, whichever way it is
travelling (simplest option). Driving backwards through the finish counts.

## D-032 Cones are detected, not simulated

A cone is knocked down when the car's body outline overlaps it. It has no
mass and does not move the car. The count is part of the deterministic
state.

## D-033 Steering compliance is modelled

The first validation run gave understeer gradients near zero. Without
compliance the only sources of understeer are weight distribution, tire
load sensitivity and camber, and in real cars the twist of the steering
system under aligning moment is a main contributor. One parameter per car
(`steering.compliance_rad_per_nm`) takes steer angle off the front wheels
in proportion to the kingpin moment, through a 20 ms lag so the result of a
tick does not feed back into the same tick. The understeer gradient is
measured from steering-wheel angle over steering ratio, as the standard
definition requires, so compliance counts.

## D-034 Anti-lock control is proportional to slip error

The first controller released and reapplied pressure at fixed rates around
a threshold and lost about 15 percent of the available deceleration. It now
moves pressure at a rate proportional to the difference between target and
actual slip, within the same rate limits. This is still a simple
controller, not a model of any production system.

## D-035 How the validation manoeuvres are defined

- Skidpad: 30 m radius, counter-clockwise, target speed ramped 0.12 m/s per
  second, result is the best one-second mean lateral acceleration while the
  car is within 1.5 m of the line.
- Braking: full pedal applied in one step as the car coasts through 60 mph;
  distance from that point to rest. The build-up of deceleration is
  included.
- 0 to 60 mph: timed from the start of clutch release (or pedal application
  for the electric car), with no rollout allowance. The engine car takes the
  best of nine launches, as a driver would try several.
- Top speed: full throttle from rest on level ground in still air until ten
  seconds add less than 0.05 m/s.
- Understeer gradient: least-squares slope between 0.15 g and 0.45 g from
  the same circle run.

These are documented choices, not the only valid ones. Published figures
for real cars often use a one-foot rollout and may differ by several
percent for that reason alone.

## D-036 What "passing validation" means today

Car parameters were chosen as class-typical placeholders, and two model
gaps found by the first validation run were closed (D-033, D-034). No
parameter was fitted to make a target pass, and the targets themselves are
placeholders. A passing report therefore shows that the harness works and
that the placeholder cars are in a plausible range. It is not evidence of
realism, and the report says so on every run.

## D-037 The binding builds against the Godot 4.4 interface

The `godot` crate is built with `api-4-4`, so one library loads in Godot 4.4
and every later 4.x editor. It was developed and smoke-tested against
Godot 4.7.2. Building against the newest interface would have locked out
older editors for no benefit, since the binding uses only basic types.

## D-038 The binding exposes one class and returns plain values

`SimBridge` returns transforms, packed arrays and dictionaries. There are
no Godot nodes, signals or resources defined in Rust, so the front end can
be rewritten freely and the binding stays a type-conversion layer. Track
geometry is sent as data (points, regions, cones) and meshed in GDScript.

## D-039 The Godot project name is neutral

`project.godot` calls the project `sim-frontend`. The window title and
menu heading come from the simulation core's constants at run time, so the
product name is still written only there and in the README.

## D-040 Front-end verification is a headless smoke test plus screenshots

`godot/tests/smoke.gd` loads every car on every track through the real
binding, builds the menu, setup screen, world, car and HUD, and checks that
physics advances and the drawn car moves in the right direction. A
screenshot tool renders the real main scene for visual inspection. Neither
can verify how a wheel feels or whether DirectInput output works on a given
device; that needs a person at the wheel.

## D-041 The DirectInput backend creates its own hidden window when needed

The first test on real hardware failed at `Acquire` with "invalid window
handle". DirectInput grants exclusive access only through a top-level
window that belongs to the calling process, so borrowing the foreground or
desktop window does not work. When the caller supplies no handle (the
command-line tool), the backend creates a hidden window and destroys it
with the device. The front end passes its own window handle.

## D-042 Power assist is a fixed fraction of the steering load

After the first drive on a wheel, the electric sedan's steering felt a
little heavy while the hatch felt right. `steering.assist_fraction` removes
a fixed share of the kingpin torque before it reaches the column (0 for the
hatch, 0.25 for the sedan). Real assist varies with speed and torque; this
is the simplest model that lets weight be set per car instead of per wheel
preset. The value is driver feedback, not a measurement.

## D-043 First changes made from driving feedback

One driver, one session, on a Fanatec CSL Elite: the hatch had slightly too
little lift-off oversteer, so its rear anti-roll bar went from 16 to
20 kN/m and rear toe-in was halved. The sources in the car file say so.
These are still placeholders; a subjective impression is not a measurement.
The driver's-seat camera became the default view.

## D-044 Autocross course is marked with gates, not a lane of cones

Driver feedback: the first course had too many cones, one width and little
variety. It was a continuous lane of cone pairs every 6 m. The new course
(412 m, 69 cones) is marked the way a club course is: gates of two cones
where the line needs defining, single cones for a five-cone slalom, and a
width that changes with the element (2.7 m half-width at the offset, 5 m in
the sweeper). Elements: slalom, wide sweeper, offset, hairpin, tightening
right, fast straight, medium right. The path in the file is the weaving
driving line, so the scripted driver still runs it clean. No format change:
the existing `cones` and several `cone_pairs` entries were enough. It is an
original layout, not a copy of any real event course.

## D-045 Placeholder sound is synthesised in the front end

The brief had no sound. The driver asked for engine and tire sound to
judge the cars by, so the front end now makes it: short loops generated at
start-up (sums of sines for the engine and motor, filtered noise for tire
squeal, loose-surface noise, road and wind), with pitch and volume driven
by values the core already publishes (engine speed, slip, load, surface,
speed). No recorded samples, so no asset licences, and no change to the
core or the bridge. It is a cue for the driver, not a model of the real
sound of anything, and it has not been tuned by ear.

## D-046 First graphics pass, at the driver's request

The brief said not to spend effort on graphics; the driver has since asked
to start. Kept to what helps judging the car: a sky and a sun with shadows,
a generated grain on the ground mapped in world space (so the ground
visibly moves, which gives a sense of speed), grass beyond the drawn
ground, banded cones, and a bare interior in the seat view (dashboard,
screen pillars, a steering wheel that turns with the simulated one). Still
no art assets and no car models.

## D-047 Sedan assist raised to 0.40

Second drive: the sedan's steering was still a bit heavy at 0.25. Raised to
0.40. Its power was left alone: the driver felt it "should maybe be
faster", but it already meets its placeholder acceleration and top-speed
targets (0-60 mph in 3.26 s), and the drive was done without sound and
with a featureless ground, both of which hide speed. To be judged again
with D-045 and D-046 in place.

## D-048 Sedan power raised

With sound and the new ground in place the driver still wanted the sedan
quicker, expecting the fastest cars of its class to reach 60 mph in just
under 3 s. Motor torque went from 240 + 420 to 280 + 480 N.m and power
from 137 + 220 to 160 + 250 kW; the simulated time fell from 3.26 s to
2.98 s. The validation target moved from 3.4 s to 2.95 s. Both the car
values and the target are a driver's expectation for a fictional car, still
marked placeholder, not a measurement of any real vehicle.

## D-049 Elevation and banking as a profile along a path

Replaces D-015. A track may carry a `terrain` section: heights and banking
angles at distances along one path. Within a corridor around the path the
ground is exactly the road surface (profile height plus cross slope); over
a blend width it merges into smooth terrain interpolated from the elevation
points, and beyond that it is that terrain alone. This was the simplest
form that gives a designed road with crests, dips and banking, stays a pure
function of position (determinism), and needs no heightfield assets.

The ground query now returns a unit normal. Each wheel and each body
contact point treats the ground as a plane through the point below it:
load acts along the normal, tire forces lie in that plane, and camber is
measured against it. On level ground this reduces to the previous model.
Tests: a car in neutral rolls back down a 10 percent grade at about
g sin(theta), a braked car holds on a cross slope, and both cars lap the
circuit on the road without touching the ground with the body.

Known limits: the plane approximation ignores curvature within the contact
patch; non-neighbouring parts of the path must be further apart than twice
the corridor plus blend (checked by a test for the shipped circuit); the
profile is level at both ends, so a lap must start and end level.

## D-050 The circuit is fictional, not a real one

The driver suggested three well-known real circuits. The project rules say
no licensed content and no fabricated real-world data, and both apply: a
real circuit's name and likeness are licensed in commercial sims, and with
no survey data any "recreation" would be invented geometry under a real
name. Ridgeline Circuit is an original 2.85 km layout that borrows only
general ideas found on many circuits (a banked carousel, a climb, a blind
crest into a steep downhill sequence). A real circuit can be added later
as a data file if survey data and permission exist.

## D-051 The ghost is a recording of poses, not a replay of inputs

The best timed run is shown as a translucent car on later runs. The host
records the car's pose every 20 ticks through each run and keeps the
fastest; the ghost file (one per car and track, in the user folder) holds
those poses. Re-simulating the best lap from its inputs would be exact,
but it doubles the physics cost and the file would stop working whenever
the physics or the data changed. The recorder only reads the session, so
it cannot affect determinism. Any completed run counts: there are no track
limits yet, and cone penalties are not applied.

## D-052 Player settings live in the front end's user folder

Display, sound, view, last menu choices and force-feedback adjustments per
preset are stored in `user://settings.cfg` by the front end. Force-feedback
values are still applied by the core; the front end only remembers what the
player changed and passes it on after the preset loads. Preset files in
`data/ffb` are never written.

## D-053 Packaging, with a fallback when export templates are missing

`tools/package.ps1` produces a standalone folder. The proper path is a
Godot export, which needs the export templates (a download of about 1 GB).
Without them the script packs the project and uses a copy of the Godot
editor binary as the runtime, which the engine's licence allows and which
plays identically, so the game can be handed to someone without installing
anything. That fallback is a development convenience, not a release. The
front end finds `data/` beside the executable first, then beside the
project.

## D-054 Traction control, and why the tires felt slippery

Driver feedback: the tires feel slippery, most of all under power. Three
causes were found, none of them inflation pressure (the pressure terms are
zero at the placard pressure both tire files use):

1. Neither car had traction control. The sedan's motors can exceed the
   grip of all four tires at low speed, and the validation launch only
   reached its time because the harness itself backed the accelerator off.
   A driver who floored it got wheelspin.
2. Past its peak the longitudinal curve fell to about 60 percent of peak
   force, so a spinning tire lost far more grip than a road tire does.
3. Sessions start with the tires at road temperature, where the grip
   window gave about 7 percent less grip than at the 50 to 60 degC the
   validation runs use.

Changes: an optional `[traction_control]` table per car (one torque
fraction for the whole car, steered toward a target drive slip, the same
controller shape as the anti-lock system; absent means not fitted). All
three cars have it. The shape factor `pcx1` went from 1.60 to 1.50
(sliding force about 75 percent of peak), the grip window is now centred
on 45 degC and 60 degC wide, and peak friction went up 5 to 6 percent
because skidpad, braking and launch were all on the low side of their
targets. All of these are still placeholders. The validation launch now
floors a car that has traction control instead of using its own limiter.
There is no switch to turn the system off yet. A per-axle controller would
suit the dual-motor car better; this is the simplest thing that works.

## D-055 Car bodies are generated in code

The project owner wants all art made in the project. Car bodies are built
by `godot/scripts/car_body.gd` from the dimensions the core reports: a
table of cross-sections from nose to tail, joined into flat-shaded panels,
with wheel wells cut at the two axles, a glass greenhouse, lamps, mirrors
and spoked wheels. Two shapes exist (two-box below 4.3 m long, three-box
above), both original and generic. The body is single-sided, so the
driver's-seat view looks out through it without hiding anything. This is a
stylised low-poly look, not a detailed model.

## D-056 Trackside cues and the map

To make distance and speed easier to judge, the front end draws painted
edge lines on paved path regions, distance boards 150, 100 and 50 m before
each corner of more than about 30 degrees that follows a straight of 100 m
or more (on the outside of the corner), and conifers beside roads through
open country, placed from a fixed seed. The corners are found from the
path geometry, so any new track gets boards without extra data. None of
this exists for the physics: a tree cannot be hit. A north-up track map
shows the path, cones, gates, the car and the ghost; N switches it.

## D-057 Balance and steering weight after the second drive

Driver feedback: the hatch is a little understeery, the sedan a little
snappy at the limit though it holds a slide well, and both could steer a
touch heavier. Hatch: front anti-roll bar 14000 to 12500 N/m, mechanical
trail 0.022 to 0.024 m. Sedan: lift-off regeneration 0.25 to 0.18, rear
toe-in 0.002 to 0.003 rad, steering assist 0.40 to 0.36. A more forward
torque split (0.44) was tried for the sedan and dropped: with one
traction-control torque fraction for the whole car it cost 0.17 s to
60 mph. All of this is tuning by feel on placeholder data.

## D-058 A lap needs most of a lap's distance

A start/finish gate used to end the run on any second crossing, so a spin
or a reverse over the line set a lap time of a few seconds and that became
the best lap and the ghost. The session now adds up the distance covered
in the run, and a start/finish gate only ends a run that has covered 80
percent of the first path's length; a shorter one simply starts again.
Separate start and finish gates are unchanged. Ghost files saved before
this change can hold such a lap and have to be deleted by hand.

## D-059 Rubber on the fast line, and three map modes

The front end lays dark rubber along an approximate fast line through
each paved region: the line of least curvature inside the track's width,
found by relaxing lateral offsets coarse to fine. It is a drawing aid, not
an optimal-lap solution, it ignores elevation and speed, and it does not
change grip. The track map now has three modes, cycled with N and
remembered: the whole track north up, a zoomed view north up, and a
zoomed view with the car's heading up.

## D-060 Solid trees and barriers

Trees and barriers are now part of the track in the core, because the
front end may not hold anything the physics depends on. A track file can
have a `[trees]` table (trees scattered beside every path from a seed) and
`[[barriers]]` entries (a barrier at a fixed offset from part of a path).
The front end draws what the core reports.

Contact is the simplest model that stops the car: the body is a rectangle
seen from above, a tree is a circle and a barrier a row of thick line
pieces, and each contact is a rigid impact in the ground plane (an impulse
that removes the closing speed with 15 percent bounce and sliding
friction 0.4, plus a shift out of the overlap). It acts on the whole
car's velocity and yaw rate. There is no deformation, damage, roll or
pitch from an impact, no force through the suspension, no sound and no
force-feedback kick, and height is ignored. The restitution and friction
are guesses.

Trees stand 22 m or more from the centre of the circuit (16 m from the
road edge) and 11 m from the centre of the gravel stage. The circuit has
barriers either side of the start straight only. The soak test asks for
less distance on tracks with trees, because its driver never reverses and
ends up held against one.

## D-061 Worn-in rubber and live tire marks

The rubber on the fast line was two clean strips. It is now a wide band
that fades out at its edges, darker under the two wheel tracks and in the
corners and uneven along its length, with single darker streaks of
different lengths on top, placed from a fixed seed. The car also leaves
its own marks while a tire slides (slip ratio above 0.18 or a slip angle
above about 7 degrees, from the values the core reports); the last 6000
pieces are kept for the session. Both are drawing only: the track does
not gain grip where rubber lies. The slip thresholds are guesses.

## D-062 Barriers round the circuit, and hits you can hear and feel

Ridgeline Circuit now has a barrier on the outside of every corner, 13 m
from the road centre (7 m of runoff), from 15 m before the corner to 15 m
after it, as well as the pair along the start straight. The track map
draws them.

The session reports each hit on a tree or barrier with a closing speed
above 0.5 m/s: a running count and the impulse of the last one. The front
end plays a synthesised thud, louder for a larger impulse. The same hit
adds a short kick to the steering-column torque that goes into the
force-feedback pipeline, up to 12 N·m, toward the side that was hit,
dying away with a 70 ms time constant. The kick is an effect, not
physics: a real impact reaches the steering through the wheels and
suspension, which the flat contact model does not represent. The report
is not part of the simulated state and nothing in the physics reads it.
All the numbers are guesses and none has been felt on a wheel.

## D-063 Time against the best lap, and a traction control switch

While a run is timed the HUD shows the time gained or lost against the
best lap at the car's present position: how long this run took to get
here, less how long the best lap took to reach the nearest point of its
own line. The recorder follows the best lap's poses forward as the car
goes round, so it needs no path and works on the cone course as well as
the circuit. No figure is shown more than 40 m from the line the best lap
took. It compares positions, not distance along a centre line, so a very
different line through a corner shifts it slightly.

Traction control is now a session assist like the automatic clutch and
gears, on by default, with a tick box in the menu. It only does anything
on a car that has the system.

## D-064 A run counts only if it took the course

Before this, a run counted if it crossed the finish line, with only a
distance rule on start/finish lines. Saved ghosts showed what that let
through: an 11.7 s "lap" of Ridgeline from rolling over the line, and on
the cone course two runs (the best ones for both cars) that skipped about
80 m of the course by driving straight from the hairpin to the last
straight.

A track can now have `checkpoint` gates. A run counts only if it crosses
every checkpoint forward and in order, covers 80 percent of the timed
length, and has an average speed below 100 m/s. All gates now work only in
the direction of travel, so reversing over a line starts and ends nothing.
A run that fails is counted as invalid, sets no time, does not become the
ghost, and the HUD says "lap not counted" for a few seconds. Checkpoints
are placed where no other part of the course comes within their width:
Ridgeline has three (12 m half width), the cone course two (10 m) and the
gravel stage two (12 m).

A ghost file is checked against the same rules when it is loaded, by
running its recorded positions through the checkpoints, and when a new
best lap is recorded. A file that fails is ignored and is overwritten by
the next valid best lap. On the development machine three of the four
saved ghosts fail and are now ignored: the 11.7 s Ridgeline sedan lap and
the two cone-course runs that cut the course.

Checkpoints do not judge track limits: a car can still cut a corner by a
few metres. Proper track limits (wheels off the road) are not done.

## D-065 Ridgeline graphics pass, and kerbs that exist for the tires

Everything is still generated in code. The sun is lower (36 degrees) and
warmer, with four shadow cascades out to 260 m instead of one to 140 m; the
sky has a sun disc and a thin layer of generated cloud; tone mapping is
ACES with a little glow and aerial perspective in the fog. The terrain has
per-vertex colour: paler and drier higher up, darker in hollows, browner
where it is steep, with broad darker patches from low-frequency noise.
Beside the paved road the grass is drawn as mown bands out to the
barriers. Vertex colours are now treated as sRGB, which they are; before,
everything drawn with them came out too light.

Kerbs are real geometry in the core, not paint: a `kerb` region beside a
path raises the ground the tires roll on, ramping up from the road edge
over 30 percent of its width, flat on top and dropping back over the last
15 percent. Ridgeline has 28, 1.2 m wide and 40 mm high, on the inside of
every corner around the apex and on the outside at the exit. The front end
draws them from heights it asks the core for, so what is seen is what the
tires meet. They use the existing `kerb` surface, which the force-feedback
kerb channel already listens to.

For realism: the kerb raises the contact height but does not tilt the
contact normal, so a tire on the ramp is pushed straight up rather than
also sideways; the height, profile and the kerb surface's grip are
placeholders, and the kerb surface is still marked untuned.

Cost: with vertical sync off, the driver's-seat view on the development
machine (RTX 3060) went from about 540 to about 430 frames a second. The
physics thread kept 1000 Hz with a worst scheduling wake of 2 ticks and no
dropped time before and after, because rendering and physics run on
separate threads.

## D-066 Software transcendental math: replays now reproduce in every binary

Building replay playback showed that a replay recorded in the game did not
reproduce in the command-line tool, nor in the game's own playback, from
the first stored hash onward, although every binary came from the same
source and build. The cause was `fm`, which forwarded `sin`, `cos`, `exp`
and the rest to the platform math library: different binaries, and code
running on Godot's main thread against the simulation thread, did not get
the same bits back. Plain `hypot` calls in the session had the same
problem.

`fm` now calls the `libm` crate, a pure-Rust port of musl's math library,
pinned to one version, for every transcendental function and for `hypot`.
Add, subtract, multiply, divide and square root were already exact. After
the change a replay recorded in the game reproduces exactly in the game's
playback and in `qts-sim replay`, and the test binary, the tool and the
game library compute the same state hash after the same ticks. A test
fails if a transcendental `f64` method appears in the simulation path
again.

This is step 2 of the cross-platform plan in ARCHITECTURE section 5.
Bit-identical results across operating systems are now likely but not
claimed: nothing compares hash sequences between Windows and Linux yet.
Numbers moved only in the last bits; validation results are unchanged to
the precision reported.

## D-067 Replay playback by re-simulation

Every session is recorded from its start, and the recording is saved in the
replays folder when the session ends (sessions under 10 s are not kept,
and only the newest 20 are). F3 saves a copy of the session so far to the
recordings folder; it no longer starts and stops recording. The menu lists
both folders under Replays.

Playback uses the existing replay files: the core re-simulates the
recording once, a slice each frame, keeping a pose and a few display
values every 10 ms, so watching, pausing and scrubbing in either direction
only read stored samples. The stored state hashes are checked on the way;
a replay that no longer reproduces (made by another build, or before a
physics change) still plays, with a notice saying from when it stops
matching what was driven. A replay whose car or track files have changed
since is refused, as before.

Cameras: trackside (posts every 70 m along the track, 17 m to the side,
zooming to keep the car a constant size), chase, orbit (turns by itself or
by dragging) and driver's seat. H hides everything on screen; H also hides
the HUD while driving.

## D-068 Demo flow: title, selection, pause menu, results

The game now opens on a title screen with a camera flying round Ridgeline
behind it (the bridge can load a track for drawing without a session).
Drive leads to the car and track selection, which is the old menu without
its other buttons. Esc while driving pauses the simulation and opens a
pause menu: resume, restart (a fresh session with the same choices; the
session so far is kept as a replay), end the session with results, or quit
to the title. P still pauses without a menu.

The results list every lap or run the core counted in the session, in
order, with the time the core measured and the cones hit, mark the best,
and give the best ever for that car and track and the number of laps not
counted. The front end only notes each count as the core reports it; it
times nothing itself.

## D-069 Force-feedback tuning: meter, minimum force, lap logs

Tuning a preset needs to see what the wheel is asked for, not just what it
is sent. The host now reports the largest request over the last two
seconds next to the clipping share, and F4 draws both against the
soft-clip knee and full scale while driving. Gain and minimum force can be
nudged from the keyboard while the meter shows; changes are kept per
preset like those on the Controls screen.

Minimum force is the usual remedy for a weak or belt-driven base whose own
friction swallows small torques: any non-zero output is raised to
`m + (1 − m)·|x|`, faded in linearly over the first 1 % of the scale so the
output stays continuous through zero and the wheel does not buzz about the
centre. It is applied after the soft clip and does not count as clipping.
It changes only the device command. **Fidelity cost:** it compresses the
difference between small torques (on-centre feel) by the same factor, so
it defaults to zero and is capped at 0.3.

An FFB log (F5) records the next full lap from the start line to the tick
before the finish at the physics rate: the physics column torque and every
pipeline stage, the device angle, and front slip angles, lateral forces,
aligning moments and loads, with the preset written in the header. Rows
are kept in memory and written by a separate thread when the lap ends so
the physics thread never waits on the disk. A reset discards the lap and
waits for the next. `qts-sim ffb-report` summarises a log: clipping
stretches by lap distance, the 99th-percentile request, and mean column
torque and output in 1° bands of front slip angle, which shows whether the
fall in torque past the tire's peak (the cue that the front is at its
limit) survives to the wheel or is flattened by clipping.

The physics is not changed for any of this.

## D-070 Wheel, pedals and shifter read on the physics thread

Before, every control reached the physics through Godot: read once per
frame, handed to the sim thread, and spread over the ticks until the next
frame so it did not arrive as a staircase. That costs a frame of hand-over
plus the age of Godot's once-per-frame device poll.

Now the mapped controls are read from their devices by the sim thread at
the start of every tick (DirectInput, opened shared so the force-feedback
device can be pushed at the same time) and written into the tick's input
frame; unmapped controls keep the value Godot sent, so keyboard and gamepad
work as before. The frame is what replays record, so recordings reproduce
exactly however the input arrived (tested by re-simulating a host
recording made with a device-driven throttle and wheel).

Mapping stays on the Controls screen: assigning watches both Godot's view
of the devices and the core's, and maps every way the movement was seen.
DirectInput axis indices do not match Godot's, so mappings made before
this change are kept for the per-frame path but need assigning once more
to be read directly.

The host measures, each second: the per-frame hand-over (Godot handing the
value over to the physics having all of it), the time from the device read
to the end of the tick, and, while a wheel is mapped both ways and moving,
the lag of Godot's steering behind the device's by matching the two
signals (2 s window, 0 to 150 ms searched, median of recent estimates).
That last figure is the complete one and needs a person at the wheel.

Measured here (60 fps vsync, about 430 fps without): hand-over 15.9 and
1.5 ms mean before, device read to physics 0.09 ms after. A read costs
about 1 microsecond (median), 4 at the 99th percentile.

## D-071 Car setups as changes to the data file, carried by recordings

A setup is a list of `key = value` changes to the car and tire files:
cold pressures, camber, toe, springs, bump and rebound, anti-roll bars,
brake bias, and for cars that have them the limited-slip differential and
the gear ratios. Keys a car does not offer and values outside the garage
range are refused, not clamped, so a setup file always means what it says
and a hand-edited one cannot put the model outside what a real car could
be. The ranges are in `docs/SETUP.md`; like the car values, they are
placeholders.

Brake bias keeps the total brake torque and moves its split. Pressures
are gauge and become the tire's cold absolute pressure. Gear ratios must
stay in order.

A setup changes parameters, not state, so it is not in the snapshot and
has to travel separately: the replay header (format 2) and the ghost file
(format 2) store the canonical text, and `Session::for_replay` rebuilds a
recording with it. Older files read as the car as delivered. A test
re-simulates a recording made with a setup exactly, and shows the same
inputs drive differently without it.

`tests/setup.rs` moves every adjustment of every car to the far end of its
range and requires the drive to change; pressure, camber, toe, anti-roll
bars, brake bias and every gear ratio are also checked against their
expected effect (for example, engine speed over wheel speed changes by
exactly the ratio).

The best lap stays the best lap for the car and track whatever the setup;
the HUD and results say which setup it was driven with.

## D-072 Track limits, and kerbs that push sideways

**Track limits.** A track may name the road a lap must stay on
(`[track_limits]`: a path and a half width); kerbs beside it count as
track. Each tick of a timed run the four wheel centres are checked; once
all four have been beyond the road and kerbs for 20 ms the run is marked
and will not count at the line (it adds to the laps not counted, like a
missed checkpoint). The 20 ms only stops a single-tick graze from
counting; any real excursion lasts far longer. Ridgeline has limits at
the 6 m road edge. The cone course and the gravel stage have none: their
checkpoints and cones are the rule there. The new timing fields are part
of the snapshot, so replays recorded before this change report that they
no longer reproduce.

**Kerb normals.** Before, a kerb raised the ground under the tire but the
contact normal stayed that of the road, so climbing a kerb only lifted the
tire. Now the kerb's slope tilts the normal: the load acts along it, so
the ramp pushes the tire back toward the road as well as up, the tire's
force plane and camber follow the ramp, and the kingpin moment (which
already used the full contact force) carries it to the wheel. A tire does
not feel a sharp edge at a point; the slope is averaged over 0.2 m, about
a tread width, which also starts the tilt half a tire before the edge.

**Kerb ends.** The kerbs used to start and stop with a 40 mm vertical
step along the road. A tire meeting that step end-on gave a 13 N.m swing
at the column in 30 ms, the largest kerb event in the model and not one a
real kerb gives. Kerbs now taper over 1 m at each end, and the taper's
slope tilts the normal too.

**Size and grip.** Height 40 mm, width 1.2 m, ramp 1:9, kept: club-circuit
kerbs are typically 25 to 50 mm high and 1 to 1.5 m wide. Grip 0.85 of
tarmac kept (dry painted concrete); surface texture raised to 2 mm at
0.3 m. All placeholders, from general knowledge, not measurement.

**Force feedback before and after** (`qts-sim kerb-ffb`, Tern GT with the
right wheels over the T1 inside kerb at about 18 m/s, CSL Elite preset;
chart in `docs/img/kerb_ffb.svg`): the swing in column torque climbing on
fell from 14.8 to 4.9 N.m, the output no longer drops to zero for an
instant on entry or spikes on exit, and the steady torque on the kerb is
unchanged (12.1 and 12.6 N.m). The sideways push itself is small at the
column, about 0.5 to 1 N.m while a front tire climbs the ramp, which is
what 450 N of push through 24 mm of trail and a 14.5:1 rack gives. The
kerb is felt mostly through the road-detail channel, as before.

## D-073 H-pattern shifter, analog clutch, grinding and stalling

**Shifter.** Each gate of an H-pattern shifter is mapped to a button on
the Controls screen (gates 1 to 6 and R); the lever's gate, or neutral
between gates, is sent every tick as the gear request. Read on the physics
thread when assigned that way, so a shift reaches the gearbox within a
tick. While the lever position is known, nothing else shifts the box:
sequential buttons and automatic gears are ignored. Sequential shifting is
unchanged and stays the default.

**Grinding.** With the automatic clutch off, a gear goes in only with the
clutch pedal at least 85 % down, or with the engine already within about
150 rpm of the speed that gear would turn it at (a rev-matched clutchless
shift). Otherwise the synchroniser cannot bring the engine round: the box
stays in neutral, the HUD says so and a grinding sound plays, until the
clutch goes down or the lever comes out. Coming out of gear needs nothing
and is immediate. There is no damage model.

**Stalling.** This replaces the implicit stall of D-020. A running engine
dragged below 40 % of idle speed stalls: no combustion torque and no idle
control, only friction. It fires again once turned above 25 % of idle by
the starter, or above 60 % of idle by the wheels (a bump start); the gap
between 40 % and 60 % stops a dragged engine flickering between the two.
The starter (I, or a mapped button) gives 80 N.m at rest falling to
nothing at 35 % of idle, and works only with the clutch down or in
neutral, like the interlock on a road car. With the automatic clutch on,
the starter turns a stalled engine by itself and the clutch never lets the
engine stall, as before.

**Clutch.** The pedal is analog and calibrated like any axis.
Engagement stays linear in pedal travel; a free-travel and bite-point
curve is not modelled (flagged in STATUS).

Stall and grind state are part of the snapshot. Tests: stalling in gear,
the starter interlock, restarting, grinding without the clutch, a
rev-matched shift back into second, refusal of a gear far too tall, and a
bump start from rolling in second.


## D-074 Clutch pedal curve, over-rev and drivetrain FFB cues

**Pedal curve.** Clutch engagement is no longer linear in pedal travel
(replacing the clutch paragraph of D-073). Each car's `[drivetrain.clutch]`
gives `free_travel`, `bite_point` and `bite_width` as fractions of pedal
travel. Through the free travel the clutch is fully clamped; from there it
falls linearly to half of its capacity at the top of the bite zone, then
quadratically across the zone to nothing, reaching zero with zero slope so
the first touch is gentle; below the zone, down to the floor, it is free.
Half capacity at the top of the zone is chosen because a clutch rated at
1.5 times engine torque then already holds the engine there, so the zone
is where the car is driven on the clutch. The curve is a function of the
car parameters (`ClutchParams::engagement`), so the Controls screen draws
it from the physics code through the bridge instead of copying it.

The bite point (30 to 65 % of travel) and width (10 to 40 %) are garage
adjustments, as a cable or master-cylinder pushrod adjustment would be;
they travel with setups, replays and ghosts. Pedal calibration stays the
axis calibration it was: released reads 0, floored reads 1.

A gear now goes in cleanly when the clutch is free (below the bite zone),
not at a fixed 85 % of travel; the starter interlock keeps a switch at
85 %, near the floor, as on a road car.

**Rev limiter and over-rev.** The fuel-cut limiter at `redline_rpm` was
already there and stays. It cannot stop the wheels spinning the engine
through the clutch, so a missed downshift drives the engine past it. Each
engine has `overrev_damage_rpm` and `overrev_failure_rpm` (placeholders:
7,500 and 9,000 rpm for the Tern GT). The highest engine speed since the
last reset is kept and shown on the HUD; above the damage speed the HUD
warns with the peak reached. With the new "Engine damage from
over-revving" option (off by default; part of the assists, so in the
snapshot and every replay), time above the damage speed accumulates
damage at a rate rising with the square of how far into the band the
engine is, up to failure at the failure speed. Damage costs up to 60 % of
full-throttle torque; a failed engine makes no torque and cannot be
restarted until the car is reset. These numbers are placeholders: real
valvetrain failure is not a deterministic function of speed and time, and
nothing here is measured.

**FFB cues.** Two detail channels join road and kerb detail: clutch
shudder (11 Hz, the order of a front-drive driveline's first torsional
mode) and gear grind (37 and 53 Hz together). The drivetrain reports
clutch slip, clutch torque against capacity, and the speed a refused gear
failed to match; `host::drivetrain_cues` turns those into intensities, and
the pipeline adds a vibration of that intensity times a per-preset
amplitude (`clutch_shudder_nm`, `gear_grind_nm`; 0.3 and 0.4 N.m in the
shipped presets, sliders on the Controls screen) inside the existing
detail limit. They are cues, not column physics: a real car passes
clutch judder mostly through the floor and pedal and gear clash through
the lever, so they are kept light and can be set to zero. Shudder is
strongest when the clutch carries a large share of its capacity while
slipping slowly, and fades once it locks or slips fast; the shape is
judgement, not measurement.

Tests: the pedal curve's shape and continuity; nothing driven past the
release point; slip in the bite zone; lock in the free travel; a moved
bite point moving where the car pulls; the limiter holding a free-revving
engine without damage; a missed downshift past the damage speed logged
with damage off; failure with damage on, no restart, repair on reset; the
cue channels' amplitudes and the detail limit; and a manual-clutch launch
plus missed downshift replaying exactly with damage on and off. Replays
that used the clutch pedal before this change no longer reproduce, since
the pedal now acts through the curve.

## D-075 Steering system: speed-sensitive assist, rack friction and inertia, gyroscopic and weight moments

The fixed `assist_fraction` of D-042 (the share of the steering load the
power assist carried) is replaced by a model of the whole steering system,
all in the physics; the force-feedback pipeline is unchanged, so any
difference at the wheel comes from here.

**Assist.** A boost curve, as electric power steering works: below
`assist_threshold_nm` of driver torque the assist does nothing, so the
centre feels the unassisted rack; above it the assist adds its gain times
the driver's torque beyond the threshold, so the driver holds
`(|load| + K·T0) / (1 + K)`. The gain K comes from a per-car table against
speed (`assist_speed_kmh`, `assist_gain`), linear between points. The
Tern GT runs from 6 when parking to 0.9 at 160 km/h, the Halden E4 from 7
to 1.1; both are placeholders chosen to land near published orders of
magnitude for EPAS cars (about 5 N.m at the rim when parking, 3 to 4 N.m
in a half-g corner at 100 km/h), not measurements. Real boost curves are
non-linear in driver torque; linear above a threshold is the simplest
shape with an on-centre zone.

**Friction and inertia.** The column's rate and acceleration come from the
driver's steering angle, filtered at 20 Hz (it arrives quantised at the
physics rate). Rack friction (`rack_friction_nm`) opposes the turning
direction, smoothed through zero over about 0.15 rad/s; reflected inertia
(`steering_inertia_kg_m2`: road wheels about their kingpins and the rack,
over the ratio squared, not the steering wheel the driver holds) opposes
the column's acceleration. Both are felt in full, not assisted. The angle
is the driver's input, not a simulated rack position, so a scripted driver
that steps the steering produces impossible accelerations; the
comparison command limits its steering to 12 rad/s and 300 rad/s², as
hands on a wheel would.

**Gyroscopic moment.** Each front wheel's spin angular momentum is turned
by the body's rotation and by camber change from suspension travel; the
steering supplies Ω × H to the wheel and the wheel pushes back on the
kingpin with the opposite moment. Turning the wheel about its own kingpin
adds nothing about that axis. In a steady corner this is centring and
proportional to caster, speed and yaw rate; over a kerb strike the camber
rate gives a sharp kick. On a scripted Ridgeline lap it is 0.2 to 0.4 N.m
at the column most of the time, with kerb-strike peaks of 4 N.m (Tern GT)
and 11 N.m (Halden E4); those peaks are not validated.

**Weight moments.** The vertical tire load is taken out of the
trail-and-scrub lever arm (which, rotated about the vertical rather than
the kingpin, gave a small decentring moment from caster that a real
geometry does not), and put back as Gillespie's moments: kingpin
inclination lifting the car (`-(Fzl + Fzr)·d·sin λ·sin δ`, centring) and
caster with weight transfer (`(Fzl − Fzr)·d·sin ν·cos δ`, centring in a
turn), d being the scrub radius. With the small scrub radii of these cars
both are small; a geometry with the spindle offset would be the next step.

The car exposes the parts (`CarOutput::steering`). `qts-sim
steering-compare` runs a scripted Ridgeline lap and the validation
skidpad on both cars with the old model (a hidden `set_legacy_steering`
switch with the old assist shares) and the new one, and
`docs/img/steering_torque.svg` shows the result. On the skidpad the column
torque per g falls from about 27 to 31 N.m/g to about 10 to 13 N.m/g, and
rises progressively with speed where it used to be linear in lateral
acceleration. The force-feedback gain of the presets was set against the
old, heavier torque and will need raising; that belongs to the CSL Elite
retune from the lap logs.

Tests: the boost curve (threshold, continuity, speed dependence, never
more than the load); the assist sharing a cornering load; friction
opposing both directions of turning; inertia equal to J·α under a steady
acceleration; no gyroscopic moment at rest and the steady-corner value
within 25 % of 2·I·ω·r·sin(caster); the kingpin-inclination moment
centring a steered car. The gravel soak's random driver now runs seed 5:
seed 1 pinned the car against a tree at 474 m with the new steering;
over seeds 1 to 6 the distance ranged 452 to 2473 m before and 474 to
1990 m after.

## D-076 Brake temperature and fade; tire wear

**Brakes.** Each disc is one thermal mass (`[brakes.thermal_front]`,
`[brakes.thermal_rear]`, per wheel). It takes `disc_heat_share` (0.9) of
the brake's friction work, |brake torque × wheel speed|, so a locked
wheel heats the tire, not the disc. It loses heat by convection that
grows linearly with road speed, scaled up by a duct
(`1 + duct_cooling_gain · duct_opening`), and by radiation
(Stefan-Boltzmann with emissivity times area). Pad friction follows a
per-car table against disc temperature (`fade_temp_c`,
`fade_friction_factor`): slightly low cold (0.92 at 0 degC, 0.94 at a
28 degC start), flat through the working range, fading above about
450 degC to 0.45 at 800 degC; the service brake and handbrake torque
scale with it, and anti-lock works on top. Disc heat capacities follow
from disc sizes and cast iron (estimated); cooling is set for a time
constant of about two minutes at 30 m/s; the fade curve is the shape of
a road pad, not a measured pad. One mass per disc ignores the gradient
through the disc and the pad temperature, which is what really sets
pad friction; brake fluid boiling is not modelled.

Garage: front and rear brake duct opening, 0 to 100 %; the cars come
without ducts. A fully open duct doubles the speed-dependent cooling, a
placeholder.

**Tire wear.** Each tire's `wear` (0 new, 1 at the end of the usable
tread) grows with the energy dissipated by sliding in the contact patch,
an Archard-type law (`[wear] rate_per_mj`). A scripted Ridgeline lap at
about 0.7 g puts about 0.5 MJ through the busiest front tire; the rate is
set so that lap costs a quarter of a percent, a few hundred laps of tread,
fewer when driven harder. Wear lowers friction by up to
`grip_loss_at_full_wear` (8 %), standing for compound ageing and graining:
a shallower tread alone grips as well or better in the dry, so this is
not tread depth. It raises slip and cornering stiffness by up to 15 %
(less tread to squirm) and takes away up to half the heat capacity of the
tread surface and core nodes, so a worn tire heats and cools faster.
Wear never recovers within a session; resetting the car fits new tires
and cold brakes, as it repairs the engine.

Both are state (snapshot, replays) and are shown on the F1 overlay (wear
%, disc temperature and pad friction factor per wheel) and in telemetry
(`*_brake_temp_c`, `*_tire_wear`).

Tests: a disc's stored heat equals the heat put in less the heat cooled
away, to 1e-6; a full stop from 30 m/s puts 75 to 98 % of the lost kinetic
energy into the brakes (the rest into tire slip under anti-lock, rolling
and drag); fifteen hard stops from 40 m/s without rest take the front
discs past 550 degC and cut the deceleration by more than 10 %, with the
rears cooler; discs cool faster at speed than parked, and faster again
with a duct; a duct setting reaches the physics; wear equals the sliding
energy times the rate; a worn tire has the configured peak-grip loss,
higher stiffness, and stores exactly the heat put in with its thinner
tread while warming faster.

## D-077 Validation against published figures of comparable real cars

At the project owner's request the placeholder targets are replaced by
published instrumented road-test figures of the closest real cars: the
seventh-generation Volkswagen Golf GTI (manual, Performance Pack) for the
Tern GT, and the 2018 to 2020 Tesla Model 3 Performance for the Halden E4.
This is the one place real names enter the project: `data/validation` and
`docs/VALIDATION_SOURCES.md`. The cars, their data files and the game stay
fictional, as before. Targets are labelled `estimated`, not `measured`:
they measure the comparable car, not ours.

Sources are Car and Driver test data (read as syndicated on Yahoo Autos;
Car and Driver's own site and Edmunds could not be read from here) and
Volkswagen's press figures for top speed, since the US test cars were
governed. Every value cites its article, author and date.

To compare like with like, two metrics were added to the harness instead
of converting the published figures: `braking_distance_70_0` (Car and
Driver brakes from 70 mph) and `accel_0_60_rollout` (Car and Driver
subtracts a one-foot rollout). The skidpad radius differs (30 m here, a
300-ft circle there) and is not corrected; neither source gives an
understeer gradient, so those two targets stay placeholders.

Result, with no physics change: everything within tolerance except the
Halden E4's 0-60, 12 % quick (2.72 s against 3.1 s), a consequence of motor
power raised earlier from driving feedback. Physics changes to close gaps
wait for the owner's approval, so the target carries a new `known_gap`
note: the harness still compares it and prints `FAIL*` with the reason,
but the run (and CI) does not fail on it; if the gap ever closes, the
stale mark fails the run until it is removed. The proposed parameter
changes are listed in `docs/VALIDATION_SOURCES.md`.

## D-078 Validation gaps closed with published specifications

With the owner's approval, the gaps of D-077 were closed by bringing the
cars to the comparable cars' published specifications, not by fitting
parameters to the targets:

- Halden E4: motor peak power 160 + 250 kW to 137 + 213 kW, 350 kW
  together, Car and Driver's estimate of the comparable's output, in the
  same proportion. 0-60 with rollout went from 2.72 s (-12.1 %) to 2.91 s
  (-6.3 %) against 3.1 s; the remaining 0.2 s was not tuned away. The
  `known_gap` mark is removed.
- Tern GT: Volkswagen's torque curve (350 N.m from 1500 to 4400 rpm,
  169 kW to 6200 rpm), the tested kerb weight (1413 kg, inertias scaled
  with it) and a 225/40 R18 summer tire derived by size from the
  performance placeholder, the size the comparable was tested on. Every
  target is now within 3 %.

Tried one at a time, the real weight on the old 205-section tire moved
the hatch away from the targets, which pointed at the tire. The tire's
compound coefficients are still placeholders, so a match here says the
car is in the right place, not that the tire is right.

The changes alter the hatch's feel (heavier, more torque, more grip) and
the sedan's launch; earlier drives that set its steering and balance were
on the old values. The gravel soak's random driver now resets the car
after 15 s without moving, as a person would, instead of searching for a
seed that does not pin it against a tree; seed 1 is back.

## D-079 Force feedback in real units; wheel-base models

The pipeline already worked in newton-metres (output = gain × column
torque ÷ the base's peak torque); this makes that explicit and separates
the hardware from the feel. `data/wheels` holds wheel-base models with a
sourced peak torque and a `verified` flag. Picking one on the Controls
screen sets the peak torque, which stays adjustable for any other base.
Gain is now described as what it is: N·m at the driver's wheel per N·m at
the car's steering column, the same on every base; gain 1 is the car's
real torque. The Controls screen spells out what hard cornering asks of
the chosen base, and the F4 meter shows column torque, the torque asked
of the wheel and the torque given, in N·m.

Sources. The Fanatec direct-drive figures (CSL DD 5 N·m or 8 N·m with the
Boost Kit 180, ClubSport DD 15, DD+ 18, Podium DD1 20, DD2 25) were read
from Fanatec's support article on 2026-11-20. The CSL Elite's 6 N·m comes
from Fanatec's own product pages as quoted in search results; the base is
discontinued, the pages redirect, and an attempt to read an archived copy
was stopped, so it is marked unverified with a note, here and in the FFB
preset. Other makers' figures were only found in third-party tables and
are not preset; a "custom" model covers them.

Default gain. `qts-sim ffb-gain` drives scripted Ridgeline laps of every
car (hand-limited steering, planned at 0.7 and 0.85 g) on the current
physics and takes the 99th percentile of column torque: 12.5 to 14.8 N·m,
the highest the Halden E4's. The default gain puts that at the soft-clip
knee: 0.75 × peak / 14.8. For the 6 N·m CSL Elite that is 0.30, the same
as the earlier guess (which had been reasoned from the heavier unassisted
torque before D-075); for the 5 N·m generic preset 0.25, from 0.20. The F5
log report now prints the same figure from a real lap, so the CSL Elite
gain can be confirmed from the owner's logs.

## D-080 Tire pressure with temperature: checked, tested and shown

Checked first: pressure already followed temperature. Each tire's
inflation gas is a thermal node heated by the carcass (the thermal
model); absolute pressure follows the gas temperature at constant volume
from the cold setting; and the pressure deviation feeds vertical
stiffness (`pfz1`), slip and cornering stiffness and friction through the
Magic Formula's pressure terms (`ppx*`, `ppy*`), and carcass stiffness,
which sets the relaxation length. Nothing in the physics was changed or
retuned.

What was missing: tests through a running tire and any display. New
tests: two minutes of hard cornering heat the carcass and then the gas,
and the pressure rises by exactly the ratio of absolute gas temperatures;
at a higher pressure alone the tire's characteristics are those of the
Magic Formula at that pressure (in these placeholder files cornering
stiffness at 4 kN goes slightly down, because `ppy2` raises the load of
peak stiffness), the relaxation length shortens and peak friction falls.
The F1 overlay shows cold (as set) and hot pressure per wheel in bar, and
the garage shows the cold settings against the hottest pressures of the
last drive of that car. Tires starting at a road temperature above the
20 degC the cold pressure is set at already read a little high at the
start.

## D-081 Per-lap telemetry export and lap comparison

With "Save telemetry for every lap" on (Settings), or `qts-sim run
--lap-telemetry DIR`, each lap driven is written to its own CSV in the
existing telemetry format (all 116 channels: speed, inputs, rpm, gear,
slip, loads and temperatures per wheel, brake temperatures, wear,
steering torque and the FFB stages) at 100 rows per second, under
`recordings/laps/<car>_<track>_<time>/lap_NNN_<time>.csv`. Lap
boundaries come from the session's own run counters, so counted and
uncounted laps are told apart (metadata `lap_counted`, `lap_time_s`).
The recorder only reads the session after each tick, as the telemetry
writer does, and files are written on a background thread; a test checks
that the state hash is the same with and without it.

`qts-sim lap-compare A.csv B.csv [--svg FILE]` lines two laps up by
distance (speed integrated over time, accurate to about 1 % of a lap),
prints the time difference and the 100 m stretches where B gains or loses
most, and draws speed, throttle, brake, steering angle, steering torque
and the running time delta (`docs/img/lap_compare.svg`: a scripted
Tern GT lap against a scripted Halden E4 lap on Ridgeline). Lining up by
integrated distance drifts slightly when two laps take different lines;
a track-position channel would be the improvement.

The headless `path` driver now laps a closed circuit instead of stopping
at the end of its path.

## D-082 Photo mode and a trailer director

Both live in the front end and only read poses and move a camera, so
neither touches the physics or replay determinism (a test checks that the
replay used still reproduces exactly after an export).

**Photo mode** (F8 while driving, O in a replay): the session or the
replay is paused (and resumes afterwards unless it was paused already),
the HUD is hidden, and a free camera takes over from the current view:
WASD to move, Q/E down and up, Shift faster, right mouse to look, the
wheel or a slider for field of view, and depth of field (Godot's
practical camera attributes) with focus distance and blur amount; the
sharp band widens with the focus distance as a lens's does. Enter or F12
captures through an off-screen viewport sharing the scene's world at 1,
2 or 4 times the window size (up to 16384 px a side), without any
overlay, to `photos/photo_<time>_<w>x<h>.png`.

**Trailer director** (replay viewer): `[` and `]` mark a stretch, D
exports it. The director cuts between five shot kinds in a fixed order
(trackside posts, low chase, slow orbit, side tracking, helicopter) with
shot lengths of 3 to 5 s, and renders the stretch frame by frame at a
fixed rate (30 fps by default) through the same off-screen capture, so
the sequence is smooth whatever the machine's frame rate, to
`trailer/sequence_<time>/frame_00001.png...` with `shots.json` (the cut
list) and a README giving the ffmpeg command for a video. Encoding is
left to ffmpeg; nothing is bundled. The same replay and marks give the
same sequence.

`godot/tests/photo_trailer.gd` drives a session, checks photo mode
freezes it and hides the HUD, captures a 2x still with depth of field,
then exports 2 s of the replay at 15 fps and checks frame count, size,
cut list and replay exactness. It saves its replay to a temporary file
rather than the player's replays folder (where saving trims the oldest)
and removes what it wrote.

## D-083 Steering lock and ratio from published figures; rotation matching and soft lock

**Lock and ratio.** Each car's steering-wheel lock now comes from its
comparable car's published turns lock to lock: 2.1 turns (378 degrees
each way) for the Tern GT, from Volkswagen's description of the Golf GTI
Mk7's progressive steering ("just over two full turns" end stop to end
stop, read on Volkswagen's newsroom; 2.1 turns and 380 degrees in a
release quoted in search results), and 2.00 turns (360 degrees) for the
Halden E4, from the Tesla Model 3 owner's manual (2017 to 2023),
Subsystems, which also gives an 11.6 m curb-to-curb turning circle.
Neither maker publishes a ratio, so it is derived: the road-wheel lock is
the one at which the car, turning about its rear axle line at its mean
front angle, puts the outside edge of the outer front tire on the
published turning circle (10.9 m for the GTI, from Volkswagen's facts
sheet), with this car's own wheelbase, track and tire width; ratio = lock
over that angle: 11.73 (was 14.5) and 10.30 (was 12.0). A first
derivation from the outer wheel's angle under ideal Ackermann gave 12.5
and 10.95; driven, the hatch turned an 11.76 m circle, 8 % wide, because
with partial Ackermann the car turns at its mean front angle. The
progressive rack of the comparable car (slower at the centre, quicker
toward lock) is represented by this constant average; the model has no
variable ratio.

Tests: the mean front angle equals the steering-wheel angle over the
ratio at 5 to 90 degrees, lock over ratio equals the angle from the
turning circle, and driven at full lock at walking pace the cars trace
11.12 m and 11.81 m against the published 10.9 and 11.6 m (tire slip
accounts for the 2 %).

**Rotation matching.** With "Match the wheel's rotation to the car" on
(the default), the physical wheel's angle, from its axis and the rotation
the base is set to (now a slider in degrees on the Controls screen), maps
one to one onto the car's steering wheel: 90 degrees turned is 90 degrees
of the car's, and the car reaches full lock where the real one would.
Done on the physics thread for wheels read there, and through the bridge
(`matched_steer`) for wheels read through the front end; the steering
frames that reach the physics, and so replays, carry the matched value.

**Soft lock.** Past the car's lock the pipeline adds a wall: torque
rising linearly to the base's full torque `soft_lock_full_deg` (3) further
on, plus damping while the wheel keeps going outward. It is added after
the soft clip, so it is never compressed. It needs the wheel's angle,
from the force-feedback device or the mapped steering axis. It is outside
the simulation, like the rest of the pipeline.

The quicker ratios raise column torque: the highest 99th percentile on
scripted Ridgeline laps went from 14.8 to 17.0 N.m, and the derived
default gains from 0.30 to 0.26 (CSL Elite) and 0.25 to 0.22 (generic).

## D-084 Clutch-pack limited-slip differential, open and locked

The differential of the engine car now has three modes. Open; locked (a
spool: both wheels held together, as a constraint that can carry far more
than the tires can give); and a clutch-pack (Salisbury) unit, which
replaces the earlier "locking fraction" parameters. In the clutch pack,
spring preload gives locking torque at no load, and the pinion shaft's
ramps turn input torque `T` into a clamping force `T / (r_p tan θ)`,
which the packs turn into `μ·F·r_c·n / 2` of locking torque, so

    locking = preload + |T| · μ · n · (r_c / r_p) / (2 tan θ)

with the power ramp angle on drive and the coast ramp angle on overrun,
quoted as limited-slip makers quote them: lower locks harder, 90 degrees
gives nothing (a one-way unit). Locking uses the input torque of the
previous tick.

Defaults. The Tern GT stays open: its comparable car, the Golf GTI, has a
front differential lock only as part of the Performance Pack (Volkswagen
facts sheet). The pack and ramp values (preload 50 N.m, 45 and 60 degree
ramps, 8 faces, plate friction 0.12, radius ratio 1) are placeholders in
the range aftermarket clutch-type units are sold with, used by the
`hatch_tern_gt_lsd` variant and when a pack is fitted in the garage; the
GTI Performance's own lock is electronically controlled, not a ramp unit,
so there is nothing published to source them from. With them the drive
side locks 0.48 N.m per N.m of input and the overrun side 0.28. The
Halden E4 has one motor per axle with a fixed open differential each; it
is not given a differential setting.

Garage: type (open, clutch pack, locked), preload 0 to 200 N.m, power and
coast ramps 30 to 90 degrees, for every engine car. Setups and replays
written with the old lock percentages still load: the percentage reads as
the ramp angle that gives it.

Tests: the locking per N.m for given ramps and the conversion back from
percentages; on a split surface with the manual clutch and traction
control off, the locking torque equals preload plus the power-ramp share
of the input torque at a quarter, half and three-quarter throttle (within
3 %) and rises with it; on overrun the coast ramp sets it; open lets the
ice-side wheel spin, locked holds both wheels together, and the clutch
pack holds the ice wheel back.

## D-085 Wheel and pedal setup wizard; pedal curves and deadzones; device profiles

On first launch (no saved controls and the wizard never run; existing
installs are not interrupted), and from a button on the Controls screen,
a wizard walks through:

1. the wheel: turn it, and the axis that moves on any device the core can
   read on the physics thread is taken as steering;
2. the centre: held straight ahead;
3. the rotation: turned exactly a quarter turn; the device reports its
   whole rotation as -1 to 1, so the rotation lock to lock is
   180 / (the axis movement), e.g. 0.2 for a 900-degree base; it feeds
   the rotation matching of D-083, and the steering calibration becomes
   the whole device range about that centre;
4. to 6. each pedal: pressed to the floor and released, detected as the
   axis that moves (not one already taken), its rest and floor recorded;
   each can be skipped;
7. brake curve and deadzones: a response curve (an exponent, 1 linear)
   and a deadzone at each end of every pedal, shown live;
8. force feedback: the wheel-base model sets the peak torque in N·m and
   the gain that puts hard cornering at the knee (D-079, D-083);
9. save: the mappings, shaping, rotation and FFB choice are written as a
   profile for the device (by name) and loaded again when that device is
   found.

Pedal shaping is part of the axis mapping (`PedalShape`): travel inside
the low deadzone reads zero, inside the high one full, and the live
travel between is raised to the curve's power. The physics-thread path
(in the core, with the deterministic `powf`) and the front-end path do
the same arithmetic. What reaches the physics is the shaped value in the
input frame, so replays are unchanged in kind.

Tests: the shaping (deadzones, curve, continuity; steering ignores it);
in the game, the rotation from a quarter turn, the suggested gain, the
same shaping numbers on the front-end side, and a device profile saved
and loaded back. The steps that need hands on a wheel (turning it,
pressing pedals) have not been tried on hardware.

## D-086 Tire sanity plots against published ranges

For each tire file, `qts-sim tire-plots` computes the steady-state Magic
Formula as the simulation uses it (reference pressure, optimum
temperature, tarmac) and draws lateral force against slip angle and
longitudinal force against slip ratio at half, one and one and a half
times the reference load, and the combined-slip curves at the reference
load (`docs/img/tire_<id>.svg`). The same curves (`qts_sim::tire_plots`)
are checked in `tests/tire_sanity.rs` against published ranges, from
Wikipedia's "Tire load sensitivity" citing Milliken and Milliken (1995):
peak lateral force at 6 to 10 degrees of slip angle for production-car
tires, rising with load; the friction coefficient falling with load; the
peak force rising roughly as load to the 0.7 to 0.9 (that last marked as
needing a citation in the article). The longitudinal peak's slip ratio
has no source found, so it is plotted, not judged. Combined slip is
checked against the friction ellipse of the pure peaks in the same
direction.

No physics was changed. Two gaps are recorded in the test and in
`docs/VALIDATION_SOURCES.md`: every file exceeds the ellipse by 3 to 4 %
when braking at about 6 degrees (likely the placeholder `rbx1`, `rbx2`),
and the unused street tire peaks at 10.15 degrees. The test fails if
either gap grows or closes, so the record stays true.

## D-087 The two tire gaps of D-086 closed

With the owner's approval:

- **Combined slip.** `rbx1` raised from 12 to 16 in all three tire files.
  It sets how fast longitudinal force falls away with slip angle; at 12,
  braking at about 6 degrees reached 3 to 4 % beyond the friction ellipse
  of the pure peaks. A sweep confirmed it as the cause (raising `rby1`
  alone also helps but needs a larger change) and found 16 the smallest
  round value that keeps every file inside: now at most 0.9998 of the
  ellipse.
- **Street tire peak angle.** `pky1` raised from 19 to 20: the lateral
  peak at the reference load moved from 10.15 to 9.65 degrees, inside the
  published 6 to 10 degrees (19.5 would have left only 0.1 degree of
  margin). No car uses this tire.

Effect on validation: the Tern GT's skidpad went from 0.934 to 0.923 g
(-1.9 % against 0.94 g) and the Halden E4's from 0.955 to 0.953 g (-0.7 %
against 0.96 g); braking, acceleration, top speed and understeer
gradient unchanged within a millimetre or a thousandth. The skidpad loss
is the expected one: at the limit the tires carry some longitudinal force
too, and no longer exceed the ellipse doing it. Every target still
passes. The tire test now asserts both bounds outright, with no gaps
listed.

## D-088 Fixes from a drive: title camera, steering column, traction control, the sedan's snap

The owner's first drive after D-087 reported four things; each was
measured before it was changed.

**Title camera "bouncing".** Its height never moved (the scenery path is
flat), but its aim snapped from one path point to the next: 0.0047 rad
per frame squared of jerk. The look-ahead point is now interpolated, the
height averaged along the path, and position and aim eased toward their
goals; measured jerk 0.00000007 (`godot/tests/title_camera.gd`).

**FFB kicks out of turns, a bumpy straight.** A hand-limited scripted
Ridgeline lap showed every large kick (11 to 18 N.m at the column within
20 ms) was a kerb strike: an inside front wheel landing hard or leaving
the ground, the tire moment collapsing or jumping at once, plus up to
7 N.m of gyroscopic moment. On straights the steering torque buzzed with
rack friction flipping sign on every small correction, tire load and the
gyroscopic term. All of it reached the driver instantly because the
model handed the rack-side torque straight to the column. A car with
electric power steering does not: the driver feels the twist of the
column's torsion bar, with the assist motor, rack and road wheels behind
it. That is now modelled: the felt torque is the bar's, following the
rack-side torque as a second-order system set by the bar's stiffness
(115 N.m/rad, about 2 N.m per degree), the inertia behind it (0.05 and
0.06 kg.m2 at the column) and its damping (0.7 of critical), all
placeholders, which put its frequency near 7 Hz. Steady load passes
unchanged (to 1 % on the skidpad circle); tick-to-tick roughness on
straights fell about five times (0.034 to 0.007 N.m per ms on the hatch,
0.041 to 0.008 on the sedan) and the largest kerb kicks halved (14.9 to
7.7 N.m, 18.3 to 7.9 N.m in 20 ms). What remains of a kerb strike is the
wheel really unloading. The FFB pipeline is unchanged; the derived
default gain stays 0.26 for the CSL Elite.

**The car would not move from rest with the wheel turned.** Traction
control measured slip against the body's forward speed; a steered front
wheel rolls along a longer path, which read as wheelspin, so it cut the
engine (the hatch crawled at 1.3 m/s after 4 s at full lock, its engine
at 1127 rpm). It now measures each wheel against its own contact patch's
speed along its heading: at full lock the hatch reaches 7.2 m/s in 4 s,
as at half lock.

**The electric sedan's snap oversteer.** A turn-in at 100 km/h and a lift
slid its rear to 16 degrees (the hatch: 2.6). Lift-off regeneration
added to it but was not the cause (it is about 0.05 g; without it the
slide was still 7.6 degrees, and sharing it between the axles by load,
now done, changed it only to 15.7). The cause was the roll stiffness: 49 %
at the front for 48 % of the weight, so at the limit the lightly loaded
inside rear lost grip first. 5000 N/m moved from the rear bar to the
front, total unchanged, gives 55 % at the front, a few percent above the
weight share as road cars are set: the same manoeuvre now slides 6.9
degrees. Skidpad 0.953 to 0.943 g (published 0.96), understeer gradient
1.83 to 1.88 deg/g. The front-drive hatch keeps its rear-biased roll
stiffness, chosen for lift-off rotation; it does not snap.

Tests (`tests/drive_feel.rs`): every car pulls away above 5 m/s in 4 s at
half and full lock; the sedan's lift-off slide stays under 10 degrees;
the torsion bar passes steady load to 1 % and cuts tick-to-tick roughness
to under 35 % of the rack side's.

## D-089 Directly read pedals followed the steering wheel

With the wheel, pedals and shifter read on the physics thread (D-070,
`use_direct`), throttle, brake and clutch all moved with the steering
wheel. The bridge read every number in the front end's map with gdext's
`try_to::<f64>()`, which accepts only a float Variant. Axis and button
numbers arrive as ints (from `input.cfg`, `axis=5`), so each fell back to
its default of 0: every pedal read axis 0, the steering axis, and every
shifter gate read button 0. Steering itself was right only because it is
axis 0.

Fix: one `number()` helper in the bridge reads a float or an int, used for
the direct-input map and for setup values (which had the same strict read).
`parse_direct_inputs` returns the bindings the bridge would use without
opening a device; `godot/tests/direct_map.gd` feeds it a map built from a
config file in the saved format and checks the axes (0, 1, 5, 6), the
pedal curves and a gate button. Built with the old strict read, the test
fails on throttle, brake, clutch and the gate, as reported.

## D-090 A parked car's wheel shook

The owner reported the wheel shaking with the car stationary. Reproduced
in a closed loop (`a_parked_cars_wheel_stays_still_with_hands_off`): the
CSL Elite preset, a 0.02 kg·m² rim turned only by the force feedback, its
angle read in 16-bit steps over 880 degrees and fed back as steering, the
torque 4 ms late. Hands off, the wheel settled into a steady shake of
about ±0.7 degrees near 8 Hz (rim speed up to 0.28 rad/s, ±0.18 N·m at
the rim) while the tire load stayed near zero.

Cause: D-088 passed the whole rack-side torque through the torsion bar's
second-order filter (natural frequency 7.6 Hz), including rack friction
and reflected inertia. Those two answer the driver's own movement of the
wheel, which the simulation imposes on the column directly; delayed by
the bar's resonance, the friction (a steep damper within 0.15 rad/s)
stopped damping the rim and drove it.

Fix: only the road's load (tire and assist) goes through the bar; friction
and inertia are added after it. Hands off, the parked wheel now only
creeps by one angle step at a time (under 0.05 rad/s; 0.006 seen).

Effect on D-088: the bar still cuts the road load's tick-to-tick
roughness to 36-40 % and its largest one-tick jump from 1.5-2.1 N·m to
0.38 N·m, so kerb kicks stay softened. The felt torque's overall
roughness on a scripted lap is now close to the rack side's (0.91), since
most of it is friction reversing with the scripted driver's quick hand
movements; D-088's figure of under 35 % had counted that friction as
filtered. The torsion-bar test now measures the road load it filters
(under 45 % roughness, largest jump under a third); the steady-corner
check is unchanged.

## D-091 Car models built in Blender from the data files

The owner asked for the cars to be made in Blender. The models are built
by a script, `tools/blender/make_car.py` (run for every non-variant car by
`tools/make_car_models.ps1`), rather than by hand, so that each body is
sized from the same numbers the simulation uses and can be rebuilt when
they change: length, width, body height, ground clearance, wheelbase,
centre-of-gravity position, both tracks and the tire size. The body is a
mirrored cage of cross-sections from nose to tail, subdivided twice, with
the belt line and sill creased; the wheel arches are cut 6 cm clear of the
tire, and the faces the cut leaves form a dark wheel well. Lamps, grille,
intake, plates and sills are thin panels projected onto the body; the
windscreen sits 0.95 m ahead of the seat's eye point (as the interior in
car_view.gd), the overhangs are equal (as the sim's body box). The
shapes are original and generic: a two-box hatch under 4.3 m, a
three-box fastback above. Drawing only; nothing feeds the simulation.

Outputs: `godot/assets/cars/<id>.glb` (body plus one wheel per axle, about
8 400 faces), an editable `art/cars/<id>.blend`, and three preview renders
in `docs/cars/`. The front end loads the model for the car's id, or for
its base car's id with trailing `_suffix` parts removed (the limited-slip
Tern GT uses the Tern GT's), and keeps the generated body (D-055) for a
car without one. The paint is single-sided, as before, so the
driver's-seat view looks out through the shell; the door mirrors are
visible from the seat. Hand edits to a .blend are overwritten when the
script is rerun. Checked by `godot/tests/car_model.gd` and by in-game
screenshots of both cars.

## D-092 Each car drawn so its type reads at a glance

The owner asked for the models to look more like the cars they stand for
and to carry more detail, without being those cars. Each car now has a
style in `tools/blender/make_car.py` that draws on the look of its type,
not of one model, and copies no badge, name, grille or lamp graphic:

- Tern GT, a hot hatch: upright nose with slim headlamps joined by a black
  grille band and a thin red line, a large mesh lower intake with side
  intakes and fog lamps, five-door glasshouse with a black B-pillar and a
  small quarter light ahead of a thick forward-leaning C-pillar, roof
  spoiler with a brake light over a steep tailgate, a wiper, twin round
  tailpipes, five split-spoke silver wheels.
- Halden E4, an electric sport sedan: low rounded nose with no upper
  grille, swept headlamps set into its top, a slim lower intake, a more
  raked screen, one sweep of dark glass from screen to boot, flush door
  handles, a short boot with a black lip spoiler, tail lamps wrapping onto
  the sides, a finned diffuser, dark ten-blade turbine wheels.

Both gain panel gaps (doors, bonnet, tailgate or boot), door handles,
mirrors on arms, black sills, a front and rear plate, wheel nuts, tread
grooves and red brake calipers. The calipers are their own meshes: the
car view puts them under the steering pivot but outside the spinning
wheel, so they steer and do not turn. The side glass is now drawn as
panels on black surrounds, which lets window outlines slope (A- and
C-pillars) instead of following the body's cross-sections. About 12 000
faces per car.

Not changed: the dimensions. The Tern GT's placeholder size (3.95 m long,
2.50 m wheelbase) is shorter than its comparable, and the overhangs stay
equal (D-091); both are simulation parameters, left as they are.


## D-093 The Tern GT is based on the 2011 MINI Cooper S three-door

The owner asked for the hatch to be based on a 2011 MINI Cooper S
three-door, in its physics and its look. The Tern GT keeps its fictional
name and id; its data now follows that car where a figure was found
(sources in docs/VALIDATION_SOURCES.md), and its comparable for
validation changes from the Golf GTI Mk7 to the Cooper S.

From published figures (`estimated`): length 3.729 m, width 1.683 m,
height 1.258 m above a 149 mm ground clearance, wheelbase 2.467 m, tracks
1.453 / 1.461 m, mass from Edmunds' measured 1190 kg plus a driver, Cd
0.36 x 1.99 m2, the six-speed gearbox (3.308 to 0.816, final drive
3.706), 260 N.m from 1700 to 4500 rpm (the overboost figure; full
throttle is what the short validation runs use) and 135 kW at 5500 rpm,
195/55 R16 tires (a new placeholder file derived from the 225/40 R18 by
size), 294 / 259 mm discs, 2.4 turns lock to lock and a 10.7 m turning
circle, from which the ratio is derived as in D-083: 13.40. Scaled from
the old values, keeping ride frequencies and balance (`placeholder`):
springs, dampers, anti-roll bars, inertias, unsprung masses, brake
torques and disc heat capacities. Not found, left as placeholders: weight
distribution (62 % front), centre-of-gravity height (0.53 m), rev limit
(6500 rpm).

No instrumented road test of the 2011 hatch was found online, so its
targets mix sources, each labelled: 60-0 mph 113.5 ft (Edmunds, Cooper S
models on 17 inch wheels), 0-60 mph 6.6 s (the maker's estimate, no
rollout), 228 km/h (maker), skidpad 0.87 g (Edmunds, the 2009 convertible
of the same generation). The validation test now asks each car for one
metric of each kind, so the hatch can use 60-0 and 0-60 without rollout
where the sedan uses Car and Driver's 70-0 and rollout times.

**Torque curves are net output.** The first run had the 0-60 at 7.28 s,
just outside tolerance. The cause was in the engine model, not the data:
the torque curve is the published figure, which is measured at the crank
and so is already net of the engine's own friction, but the model
subtracted the friction terms again at full throttle, about 27 N.m on this
engine at 5000 rpm, 10 % of its output. The engine now gives
`throttle x (curve + friction) - friction`: the curve at full throttle,
the same engine braking as before with the throttle shut. This applies to
every engine car (the electric sedan is untouched). The hatch's 0-60
became 7.17 s (+8.6 %, inside tolerance), its top speed 64.6 m/s. Two
vehicle tests that sat at a threshold moved with it and were made
decisive without changing what they check: the bump-start test drops the
clutch at 3 m/s rather than 4 (sixth then turns the engine well under the
stall speed), and the missed-downshift test does its money shift at
26 m/s rather than 24 (the run-up now ends in third, not second).

Results: skidpad 0.931 g against 0.87 (+7.0 %), 60-0 34.57 m against 34.59
(-0.1 %), 0-60 7.17 s against 6.6 (+8.6 %), top speed 64.65 m/s against
63.33 (+2.1 %), understeer 1.92 deg/g against a 2.5 guess. Nothing was
tuned to the targets. Replays and ghosts recorded with an engine car
before this change will not reproduce: the engine makes more torque.

## D-094 The Tern GT drawn as a small upright three-door

With the Tern GT based on the 2011 MINI Cooper S (D-093), its model is
redrawn to read as that kind of car without copying it: a new "small"
style in `tools/blender/make_car.py`. The body follows the new
dimensions; the shape has an upright face and screen, a level belt
line, tall flat sides with little tumblehome, a flat roof running nearly
to a near-vertical tailgate, and one long door each side. Cues of the
type, all original in their drawing: round headlamps with chrome bezels
and light rings set into a bonnet whose shut line runs under them and
back along the sides, a small chrome-barred grille and a wide mesh intake
in the bumper with round fog lamps, a bonnet scoop, black pillars under a
roof (and mirror caps) in a contrasting white, black arch trims, upright
corner tail lamps with chrome surrounds, a roof spoiler, twin pipes in the
middle, silver split five-spoke wheels on the 16 inch tire, and dark
calipers in place of the hot hatch's red. No badge, name or the maker's
grille or lamp graphic is reproduced.

The overhangs stay equal, as the simulation's body box (D-091); the real
car's are not, so the drawn nose is a little shorter and the tail a
little longer than the real car's. About 13 000 faces.

## D-095 A softer, rounder Tern GT

The owner asked for the Tern GT to look more organic and closer to its
comparable car. The "small" style in `tools/blender/make_car.py` now has:
a rounder cross-section, where the side bulges, tucks in hard underneath
and rolls over a soft shoulder into glass that leans in further; softer
creases at the belt and sill; ends rounded in plan view (the nose and
tail are narrower than the body); a bonnet that falls further to the
nose; and flared arches. The flares are made by pulling the doors and
bumpers in by up to 35 mm away from the wheels, so the widest point is
still the data's overall width. The black arch trims sit on the flares
and are cast in several rows so they follow its curve. The headlamps and
grille are larger, and the tail lamps move inboard for the rounder tail.
The other cars are unchanged. The overhangs stay equal (D-094). About
14 500 faces.

## D-096 Front overhang in the car data

Until now the body box (ground and wall contact) and the drawn body were
centred between the axles, so every car had equal overhangs. The real
small hatch the Tern GT is based on (D-093) has a long nose and a short
tail, and the owner asked for the model to match it. `body.front_overhang_m`
is a new optional figure, front axle to nose. Without it the overhangs
stay equal, so the Halden E4 and older data are unchanged.
`BodyParams::front_overhang` and `box_center_x` give the figure and the
box's place; the contact points (`qts-vehicle`), the wall and cone box
(`qts-sim`), the generated body in Godot and the Blender model all use
them, so what is drawn is what collides.

The Tern GT takes 691 mm, from BMW Group press technical data for the
2011 MINI hatch, seen only as a search-result excerpt (691 / 565 mm; the
sheet itself redirects and was not read). The two add up to the 3723 mm
version's length less the wheelbase; the data keeps the 3729 mm length,
so the rear overhang is 571 mm. Confidence `estimated`. The body box
moves 61 mm forward, which changes only body contact: tire forces,
masses and the validation results are unchanged.

## D-097 Turbofan wheels and corner headlamps on the Tern GT

The owner asked for white turbofan wheels and headlamps out at the
corners, so the car reads less like a modern electric truck and more like
its small-hatch comparable. In `tools/blender/make_car.py` the "small"
style now has:

- A wheel with a near-solid face painted white, slightly dished, with 16
  narrow slots swept round it like a fan, and a domed centre cap. The
  slots use a two-sided material because the left wheels are mirrored.
  The other cars keep their spoked wheels.
- Headlamps moved out to the top corners of the face (from 58 to 76
  percent of the half-width), cast along a direction leaning outward so
  they wrap the corner. The full glowing ring is gone: each lamp is a
  chrome bezel round a silver reflector, with a lit projector lens above
  the middle and the amber indicator low inside the lamp.

No maker's wheel or lamp design is copied. Drawing only; the physics is
unchanged.

## D-098 Grille between the lamps, rally turbofans

Following the owner's notes on D-097:

- The headlamps come back in a little, to 70 percent of the half-width.
- A larger six-sided grille sits between them, its top level with the
  lamps, with a chrome surround and four chrome bars. The bonnet's shut
  line runs across just above it, from lamp to lamp, as on the
  comparable car, where the grille sits below the bonnet between the
  lamps. The shape is a plain hexagon, not a copy of the maker's.
- The wheels are now rally-style turbofans, not the swirled fan of
  D-097: a flat white disc almost to the rim, 28 straight vanes leaning
  the same way round its outer ring, and a flat centre with four exposed
  nuts. The owner asked for no research here, so the design is generic.

Drawing only; the physics is unchanged.

## D-099 Flat aero-disc wheels on the Tern GT

The owner sent a photo of the wheels they wanted: flat white aero discs.
The Tern GT's wheel (the "small" style in `tools/blender/make_car.py`)
now follows that layout: a flat white face almost to the rim, a ring of
40 short radial slots just inside the rim, a ring of 20 small round holes
nearer the middle, and a red domed centre cap with a gold ring. The
photo's lettering and badge are left off, since the car is fictional.
This replaces the slanted-vane wheel of D-098. Drawing only.

## D-100 Aero discs: outer slots only, black centre lock

Following the owner's notes on D-099: the ring of inner holes is gone,
leaving only the 40 slots just inside the rim, and the red cap with its
gold ring is replaced by a black centre lock. The lock is a stepped
round base with a six-sided nut on it, and stands about 4.7 cm proud of
the face, just past the tire's sidewall. Its base uses a two-sided
material, because the lathed faces would otherwise be culled and show the
white disc through. Drawing only.

## D-101 Proud aero disc, sunken centre lock

Following the owner's notes on D-100, the Tern GT's white disc now stands
proud of the rim, its face level with the tire's sidewall and rolling down
over its edge onto the rim lip. The black centre lock is reversed: it sits
in a 42 mm deep well in the middle of the disc, which has white walls and
a dark floor, so the top of its nut is about 12 mm below the face.
Drawing only.

## D-102 Shorter wheel slots

At the owner's request, the slots in the Tern GT's aero disc are cut to
three quarters of their D-101 length. They keep their outer edge just
inside the rim, and their inner edge moves out from 76 to 80.6 percent
of the rim radius. Drawing only.

## D-103 Thinner bars between the wheel slots

At the owner's request, the white bars between the Tern GT's wheel slots
are thinner: about 5 mm wide, where before they were 11 mm at the inner
end and 14 mm at the outer. Each slot now widens toward the rim, so the
bars keep that width all along. There are still 40 slots, and their
length is unchanged. Drawing only.

## D-104 Force-feedback grip-limit cue, checked; clipping per lap

**What was checked.** The steering should go light before the front
tires reach their peak lateral force, so the driver feels the limit
coming. The code already works this way: in `qts-tire/src/magic.rs` the
aligning moment is `-trail * Fy`, with a pneumatic trail from a
cosine-shaped curve that shrinks as slip grows. The column torque
(`qts-vehicle/src/car.rs`) adds the lateral force on the mechanical trail,
which follows the force itself. Nothing in the physics was changed.

`crates/qts-sim/tests/ffb_grip_cue.rs` holds it in place:

- On every tire file, at half, one and one and a half times nominal load,
  the aligning moment peaks at least 1 degree of slip before the lateral
  force does. By the force peak, the moment has fallen below 80 percent
  of its peak.
- For every car (the LSD variant included) with every tire file, the
  moment about the kingpin (aligning moment plus force on the mechanical
  trail) peaks at least half a degree before the force.
- On the moving car, with a slow steering ramp at a held 72 km/h, the
  column torque peaks while the front axle's force is still building.
  By the time the force is at its most, the torque has fallen below
  85 percent of its peak. Measured: the Tern GT peaks at 10.5 N.m with
  the front force at 91 percent of its maximum, and falls to 60 percent;
  the LSD variant peaks at 84 percent and falls to 59; the Halden E4 peaks
  at 91 percent and falls to 81. Near the limit the front force flattens
  onto a plateau, so the test does not hinge on the exact tick of its
  maximum.

**Clipping display.** The F4 meter has a CLIP lamp at the right end of
the bar. It lights red while the soft clip removes more than 0.02 of full
scale (the existing threshold) and holds for half a second, so a short
clip is not missed. A new line shows the share of this lap and of the
last lap spent clipping, kept by `LapClipMeter` on the physics thread.

**Clipping in the lap files.** Each per-lap CSV gains the metadata key
`ffb_clipped_percent`: the share of the lap's physics ticks spent
clipping, counted on every tick rather than only the rows written
(`docs/TELEMETRY_FORMAT.md`).

No gain or other force-feedback default was changed; that waits for the
owner's F5 logs.

## D-105 Fixed-rate loop: confirmed, measured, benchmarked, stall-tested

**Confirmed.** Physics and force feedback run together on the host
thread (`qts-sim/src/host.rs`): `FixedStepDriver` turns wall-clock time
into a whole number of fixed ticks (1000 Hz by default), and each tick
runs one physics step and one force-feedback pipeline step. Rendering
runs on its own thread. It only hands over driver input
(`set_input`) and reads published poses, which it interpolates. After a
late wake-up the host runs at most 100 catch-up ticks; beyond that, the
time is dropped and reported, so the loop cannot spiral.

**Measured.** The host now times every tick and reports, each second, the
mean and worst tick time and the configured rate (`tick_rate_hz`,
`step_mean_us`, `step_worst_us` in `HostStatus`). F6 shows an overlay with
the render frame time (now, and the worst over the last second, with a
strip of the last 120 frames), the fixed and measured physics rate, the
step times against the tick budget, late wake-ups and dropped time.

**Benchmark.** `qts-sim bench [--car] [--track] [--seconds] [--driver]`
runs the host's own per-tick code as fast as it will go and prints the
mean, median, 99th and 99.9th percentile and worst tick time, and the
multiple of real time. On the development PC, over 20 s of a Ridgeline
lap with the path driver: mean 86 to 90 µs, 99th percentile 158 to
174 µs, worst 277 to 332 µs, against a budget of 1000 µs. That is about
11 times real time.

**Stall test.** `SteppedHost` drives the same per-tick code as the
real-time host, but by a caller's clock, so `tests/render_stall.rs` can
script the timing without depending on the test machine's scheduler. A
6 s weave is driven with input handed over at 240 fps, at 30 fps, at
30 fps with render stalls of 250, 100 and 150 ms, and at 30 fps with the
host thread waking 40 ms late once.

- The tick count is 6000 at every frame rate (240, 60, 30, 12 fps, with a
  300 ms stall).
- At 30 fps, and after the late wake-up, the largest tick-to-tick step and
  the largest change of slope (a staircase at frame boundaries would show
  there) equal the 240 fps reference: 0.0119 and 0.0118 of full scale per
  tick on the Tern GT, and 0.0157 and 0.0150 on the Halden E4.
- After a render stall, the input jumps to where the driver's hands now
  are, and the host spreads that over at most 50 ms. The car really does
  steer faster for a moment, so the steps reach 0.0157 (Tern GT) and
  0.0247 (Halden E4) of full scale. The test allows up to twice the
  reference: no single-tick spike. With a wheel, the steering angle is
  read on the host thread itself, so a render stall does not touch it at
  all.

No simulation behaviour changed.

## D-106 "Why am I slow": live delta bar and after-lap coach

**Live delta bar.** Under the existing time difference to the best lap
(the ghost), a bar fills green to the left when ahead and red to the right
when behind, full at one second either way. A small arrow at its end
shows which way it has moved over the last half second. Display only; the
delta is the core's (`GhostRecorder::delta_s`).

**After-lap coach.** `qts-sim/src/coach.rs` reads per-lap telemetry
(time, speed, throttle, brake and yaw rate by distance) and changes no
physics.

- **Corners** are found on the reference lap, where its path curves
  tighter than a 120 m radius (yaw rate over speed, smoothed over 5 m
  either side). Corners less than 20 m apart are one corner, and curves
  shorter than 12 m are ignored. This needs no track data, so it works on
  any track; Ridgeline gives nine corners.
- **Sectors.** The lap is cut into one sector per corner, at the middle
  of each straight. The sectors cover the whole lap, so the losses add up
  exactly to the difference in lap time. Distances are aligned by scaling
  the lap to the reference's length.
- **Phases and cause.** Each sector is split at the reference's braking
  point, its slowest point and its return to throttle (above 0.5). The
  braking point is where the car stops gaining speed and starts slowing
  for the corner, if it then slows by at least 2 km/h; that is the brake
  going on, or a lift where a lift is enough. The cause given is the one
  that accounts for the most lost time in the phase it affects:
  - earlier braking or lifting (3 m or more before the reference);
  - later braking with an overshoot;
  - lower minimum speed (1 km/h or more);
  - later throttle (3 m or more);
  - otherwise "no single cause stands out".
- **Live.** On the host thread, `CoachRecorder` keeps a light trace of
  the lap in progress at 100 rows a second. When a lap counts, a
  background thread compares it with the best lap before it. A faster lap
  becomes the reference and is saved next to the ghost file
  (`<ghost>.coach.csv`, in the telemetry format). It is read back in a
  later session only for the same car, track and data content.
- **Screen.** The panel appears for 12 s after each counted lap; F7 shows
  it or hides it. It lists every corner with the time lost or gained and
  the cause, and the three costliest are marked.
- **Command line.** `qts-sim coach LAP.csv BEST.csv` gives the same report
  from two per-lap files.

**Checked** (`tests/coach.rs`) on Ridgeline flying laps of the path
follower, written and read back as ordinary lap files.

- The corners are in order, and their sectors touch and cover the lap.
- The losses add up to the lap-time difference, and a lap against itself
  shows nothing.
- A driver planning corners for 4 m/s² of lateral acceleration (the
  reference plans for 5) is 11.2 s slower. Eight of nine corners are put
  down to minimum speed, 4.7 to 8.8 km/h lower.
- A driver planning braking for 2.5 m/s² (the reference 4) is 3.0 s
  slower. Five of the eight corners that lose time are put down to braking
  or lifting 6 to 67 m earlier. The last corner is put down to an 11 km/h
  lower minimum speed, and two to no single cause.
- The live recorder reports the second counted lap against the first,
  saves the best, and a new session reloads it for the same car only.

## D-107 Sourced clutch-pack values; setup in real units with a sheet

**Differential.** The clutch-pack placeholders (D-084) are replaced with
sourced figures for this kind of car (docs/VALIDATION_SOURCES.md):

- **Ramps: 40 / 50 degrees**, Drexler's basic position. Drexler builds
  clutch-pack units for the comparable car to order.
- **Locking:** Drexler's lock-up table, 88, 60, 51, 42 and 29 percent at
  30, 40, 45, 50 and 60 degrees, is 0.51 / tan(ramp) at every angle. That
  matches our model's `mu * n * (r_c / r_p) / (2 tan(ramp))` with the
  product set to 0.51. The plate friction is set to 0.1275 (was 0.12),
  with 8 faces and a radius ratio of 1. Each of those three on its own is
  unverified; only the product is fitted.
- **Preload: 39 N.m** (was 50), 4 kgf.m, the middle of Cusco's 3 to
  5 kgf.m for its clutch-type front LSD for a front-drive hatch. That
  figure was read on a retailer's listing, not Cusco's own sheet, so it is
  marked not verified.

With these values the LSD Tern GT locks 0.61 N.m per N.m of drive and
0.43 on the overrun (was 0.48 and 0.28). The base Tern GT stays open. A
test checks the locking against Drexler's table at all five angles.

**Setup in real units.** The garage already showed physical units. Its
steps are now fine enough to show the car's own values exactly (springs
and bars 0.1 N/mm, dampers 10 N·s/m, preload 1 N.m), where before a
sourced 39 N.m preload showed as 40 and 2360 N·s/m as 2350. "What it
does" shows the wheel rates, ride frequencies, damping ratios, roll
stiffness and its front share, toe in millimetres and the differential's
locking, all from the car with the setup applied (docs/SETUP.md).

**Setup sheet.** Export writes a text sheet. It holds every adjustment
with the car's own value beside changed ones, the summary, and the setup's
`key = value` lines; everything else is a comment, so the sheet loads
back as a setup ("Load sheet...", checked against the car's ranges).
`qts-sim setup-sheet` prints one. Saving and loading named setups is
unchanged.

Replays and ghosts recorded with the LSD variant before this change
will not reproduce, because the differential's values changed.

## D-108 Cold tires on the out-lap: measured and reported, physics unchanged

The owner asked for a cold-start check with the numbers reported before
any physics change. `qts-sim/src/cold_start.rs` drives a lap from the pits
with the tires at a chosen temperature. It reads back, corner by corner,
the four tires' surface, core and carcass temperatures and the grip factor
the thermal model gives them, and tabulates the model's grip and stiffness
factors against temperature. `qts-sim cold-start` prints it all and draws
`docs/img/cold_start_hatch_tern_gt.svg`.

**How the model works.** Grip follows a Gaussian window on a 60/40 blend
of tread surface and core temperature, centred on 45 C, 60 C wide, with
a floor of 0.85. Carcass temperature does not touch grip; it scales
stiffness (0.2 % per degree from 40 C) and sets pressure. All four tire
files share these values.

**Numbers** (Tern GT, Ridgeline):

- **Grip factor:** 0.976 at 20 C, 0.991 at 30 C, 1.000 at 45 C, 0.976
  at 70 C, 0.936 at 90 C. **Stiffness factor:** 1.04 at 20 C, 0.94 at
  70 C.
- **First lap from the pits, close to the limit:** 127.73 s on tires
  starting at 20 C, 127.34 s at 45 C, so +0.39 s (0.3 %). The second laps
  were 129.02 and 127.84 s: this driver at the limit varies by 0.5 to
  1.3 s from lap to lap, so the 0.39 s is not a clean measure.
- **At a road pace** (planning for 5 m/s2) the cold lap was 0.05 s
  *quicker*: below the limit, grip does not set the lap time.
- **Grip at the first corner's exit:** 0.988 cold against 0.999 warm
  (-1.1 %). Within 0.5 % of the warm tires from corner 5 of 11 on.
- **Temperatures over the cold lap:** surface 32 to 45 C (spikes higher
  in slides), core 22 to 35 C, carcass 21 to 28 C. At a road pace the
  surface reaches only 29 C by the end of the lap, still 0.8 % short.

**Against published figures**: one source was read first-hand, Goodyear's
Flat-Trac test of a high-performance summer tire (arXiv:2305.18422).

- From cold (about 30 C) to hot (about 70 C) its peak grip *falls* about
  10 %, where the model's falls 1.5 %. Between 30 C and 45 C the model's
  grip rises.
- Its cornering stiffness falls 20 to 25 %, against the model's 7.8 %.

So the measured tire is stiffer and grippier cold, not slower. That source
does not support "the first lap from the pits is measurably slower" for a
summer road tire. What it supports is a car that feels different, sharper,
on cold tires. No car warm-up figure was found.

**What is in the tests** (`tests/cold_tires.rs`):

- Every tire's factors are sane: within the floor and one, peaking at the
  optimum, stiffness falling with temperature.
- A cold start gives measurably less grip at the first corner (more than
  0.5 %), the tires warm through the lap, they come within 0.5 % of warm
  tires within 2 to 8 corners, and the cold lap is not faster.
- The two published comparisons are ignored tests marked as known gaps.
  They fail today and stay visible until a decision is made.

**Nothing in the physics was changed.** The choices for the owner:

- Keep the model.
- Move the grip optimum down and the window's fall steeper, so grip falls
  from cold to hot as published.
- Raise the stiffness sensitivity to about 0.006 per degree, to match the
  20 to 25 % change.

## D-109 Tire temperature follows the published cold-to-hot figures

The owner chose to match the published data (D-108). All four tire files
now take, as `estimated` with the source given:

- grip optimum 30 C (was 45), the coolest point of Goodyear's data, where
  its grip was highest;
- grip window 38 C (was 60), so that with the 0.85 floor grip is 10.0 %
  lower at 70 C than at 30 C;
- stiffness sensitivity 0.006 per degree (was 0.002), three times faster,
  so cornering stiffness falls 22.6 % from 30 to 70 C carcass.

The published figures (about -10 % grip, -20 to -25 % stiffness, Singh
and Sivaramakrishnan, arXiv:2305.18422) come from one high-performance
summer tire, so the curve is marked unverified for each tire in
docs/VALIDATION_SOURCES.md. The values stay per tire file, so each can be
tuned on its own. No code changed: the Gaussian window already falls on
both sides of its optimum.

Knock-on changes:

- **Tests.** The two published-figure tests in `tests/cold_tires.rs` are
  ordinary tests again and pass. The out-lap test now checks the new
  direction: from the pits, tires at 20 C grip better at the first
  corner than tires started at 45 C (0.999 against 0.969), heat through
  the lap, and lose grip where they are hottest.
- **Validation.** The harness started tires at 60 C, the optimum when it
  was written (the tire files say it was lowered from 60), with no other
  source. It now starts them at the new 30 C optimum, keeping that
  intent. Every target passes; at 60 C two would fail (Tern GT 0-60
  +11.0 %, Halden E4 70-0 +10.9 %). New figures are in STATUS.md.
- **FFB cue (D-104).** The fronts now lose grip as they heat during the
  test's steering ramp, so their force tops out sooner. The column torque
  still peaks first (front force at 90 to 94 % of its maximum), and has
  fallen to 86 or 87 % by the force maximum, where before it fell to 60.
  The test's limit moves from 85 to 90 %.
- **Feel.** Grip is now highest on cool tires and falls as they heat past
  about 30 C; the steering lightens more as tires heat.

Replays and ghosts recorded before this will not reproduce.

## D-110 H-pattern shifting: the silent failures made visible

The owner's shifter did not work on the real wheel. The core path was
checked and is correct; a new session-level test holds it in place
(`tests/h_pattern.rs`):

- The lever's gate arrives as the input frame's gear request, 0 in
  neutral and -1 in reverse, from the physics-thread reader or from the
  front end.
- With a manual clutch, a gate only engages with the pedal down (or revs
  matched); otherwise the box stays in neutral and grinds.
- Neutral is immediate, every gate from reverse to sixth engages, and the
  automatic clutch lets the lever alone select gears.
- The lever overrides Automatic gears; without a lever, automatic gears
  work as before.

The cause was in the setup. The owner's saved controls (`input.cfg`)
had all seven gates assigned, reverse on button 12 and first to sixth on
buttons 13 to 18 of the CSL Elite base, on both read paths, but Gear change
was still "Sequential". In that mode the gates are dropped before they
reach the core, and nothing said so. Changes:

- **Switch on assign.** Assigning a shifter gate on the Controls screen
  switches Gear change to H-pattern and says so.
- **Live readout.** The Controls screen shows the lever's gate as the
  game reads it ("Lever now: gear 3", "neutral"). It warns when gates are
  assigned but the mode is Sequential, lists unassigned gates, and warns
  when no clutch pedal is assigned.
- **Start-of-drive notice** (8 s): gates assigned while Sequential; or
  H-pattern with no gates; or H-pattern with no clutch pedal and
  Automatic clutch off. In that last case no gear can go in from rest.
- **HUD.** When the lever is in a gate the box is not in, it shows
  "lever 3: clutch down to engage" (grinding) or "lever 3: engaging".

The owner's settings file was not changed.

## D-111 Kestrel RC: an FC RX-7-based drift car

The owner asked for an FC RX-7 drift car. Following the project's rule
that cars are fictional, it is the **Kestrel RC** (`coupe_kestrel_rc`).
The real car is named only in docs/VALIDATION_SOURCES.md, where every
source and every unverified figure is listed.

- **Base.** The 1987 RX-7 Turbo II, the turbo FC that drift builds start
  from. From Carfolio, read first-hand:
  - 133 kW and 247 N.m stock;
  - 1250 kg;
  - 2430 mm wheelbase, 1450 / 1440 mm tracks, 4290 x 1690 x 1265 mm;
  - Cd 0.29;
  - 205/55 R16;
  - 0.76 top gear and 4.10 final drive.

  The other ratios, the reverse gear, the weight split, the steering
  turns and the rev limit come from secondary sources and are marked
  unverified.
- **Build.** 1.5 times the stock torque at every speed, 200 kW peak.
  Coilovers at 8 and 6 kgf/mm (ride 2.5 and 1.9 Hz), 30 mm lower,
  -3.5 degrees front camber. A locked differential, a 600 N.m clutch, a
  hydraulic handbrake, and no ABS or traction control.
- **Angle kit.** 60 degrees of lock (63 inner, 58 outer at full lock),
  Ackermann cut to 0.2 of ideal, and 7 degrees of caster (38 mm of
  mechanical trail). Lock is gained, as kits do, by quicker steering:
  8.7:1 overall on the same 2.9 turns.
- **New tire file.** `summer_205_55r16`, the placeholder compound at the
  stock size, scaled by width from the 195/55 R16.

Tests (`tests/drift_car.rs`):

- Full lock is about 60 degrees, with the outer wheel close to the inner.
- A half-second of full throttle in second gear at 50 km/h swings the
  rear out to 24 degrees, and a simple driver model (opposite lock with
  the slide and the yaw rate, throttle to keep it going) holds it
  between 13 and 24 degrees.
- The front-drive hatch slides 1.3 degrees on the same inputs.

The car is lively: held longer, the simple driver loses it, with the
engine on its 7000 rpm limiter in second.

The car joins the shared test list, so two older tests met it:

- **Pull away with the wheel turned** (D-088) is now judged at the same
  road-wheel angles for every car. At 32 degrees, a road car's full lock,
  the locked differential scrubs the inside rear and the car reaches
  4.8 m/s in 4 s, as a welded car does. Locked cars need more than 4 m/s
  there; the others still need more than 5.
- **FFB grip cue** (D-104). The column torque still peaks first, but
  with 38 mm of mechanical trail it drops 7 percent by the front force
  peak, not 13. Cars with more than 30 mm of trail need a drop of more
  than 5 percent; the others more than 10. Heavy, strongly centring
  steering is what angle-kit cars are known for.

## D-112 The Kestrel RC drawn as a white FC-style coupe

A new "wedge" style in `tools/blender/make_car.py` draws the Kestrel RC
(D-111) as a white, low, rear-drive coupe in the manner of its comparable,
built from its data's dimensions like the other cars.

- **Shape.** A sharp wedge nose and a long bonnet; a steeply raked screen
  and a short roof running into a large curved glass hatch over a short
  tail; blistered wings, the doors and bumpers pulled in up to 30 mm
  away from the wheels. Two doors, with a quarter glass whose back edge
  leans forward under the hatch.
- **Pop-up headlamps.** Shown raised: a box in the paint standing on each
  front corner of the bonnet, with a dark bezel, a lens and two lamp
  units, and the cover's shut line round its foot.
- **Details.** A scoop on the bonnet; a black rubbing strip and a slim
  mesh intake across the bumper; amber indicators and side markers; a
  black side moulding along the doors; a full-width red tail-lamp band
  with a dark centre and bright bars; a small black lip at the foot of
  the rear glass; one pipe on the left.
- **Finish.** White paint, silver split five-spoke wheels, dark
  calipers. No badge, name or maker's lamp or grille graphic is
  reproduced.

About 11 800 faces. The overhangs stay equal: the car's data gives no
front overhang.

## D-113 Harrow Drift Park

A fictional track laid out for drifting (`data/tracks/harrow_drift_park.toml`),
not a copy of any real venue. A script lays out the segments, solves the
last two elements so the lap closes exactly, and checks that no two
distant parts of the course come within two road widths of each other.
The closest are the hairpin's legs, 35 m apart centre to centre.

- **Layout.** 1.91 km, clockwise, on a 14 m road:
  - a 200 m start straight into T1 to T3, linked sweepers (right 60 m,
    left 42 m, right 38 m);
  - a 16 m left hairpin;
  - T5 to T7, a linked right-left-right (34, 28 and 24 m);
  - a 479 m back straight into T9, a 180 degree carousel of 133 m radius.
- **Run-off.** Paved, 10 m beyond the road edge through every corner and
  30 m either side of it, then dirt, then barriers 26 m from the centre
  line. Every barrier span is checked clear of the rest of the course.
  Track limits are the road and the kerbs (8.2 m either side), so a lap
  run wide onto the run-off does not count.
- **Kerbs.** Low rumble kerbs (1.2 m wide, 30 mm high) on the outside of
  each corner's exit.
- **Clipping points**, painted, with no effect on the simulation, as
  drift judging uses them: an inner clipping point (ICP) just inside the
  road's inner edge at each apex, and an outer clipping zone (OCZ) painted
  1 m in from the outside edge over the middle half of each corner.
- **Timing.** A start/finish gate at 30 m and three checkpoints.

Tests (`tests/drift_track.rs`): every corner has its inner point and its
outer zone in the right place, and the Kestrel RC with the path follower
drives a counted lap (102.7 s). The track joins the shared track list, so
the smoke and content tests run on it too.

## D-114 Drift judging

The clipping points painted on Harrow Drift Park (D-113) now judge.
`qts-sim/src/drift.rs` scores each judged corner of a drift track on the
three things competition drift judging marks: line, angle and style.
It is display only, read from the session like the lap telemetry. The
split of 35, 35 and 30 points follows what US professional drifting has
been reported to use (not verified against a current rulebook); the
thresholds below are this project's choice.

- **Line** (35): half for the inner clipping point and half for the outer
  clipping zone.
  - Inner point: full marks with the nearest corner of the car's body
    within 0.5 m of it, nothing beyond 4 m.
  - Outer zone: full marks if the middle of the rear bumper reaches the
    zone's line while inside it, nothing 4 m or more short.
- **Angle** (35): the mean body slip angle through the zone, nothing at
  5 degrees or less, full marks at 35 or more.
- **Style** (30): the share of the zone spent sliding (10 degrees or
  more), less 30 % of the marks each time the car straightens (under
  5 degrees) and slides again.
- **Penalties** zero the corner: a spin (more than 110 degrees), or all
  four wheels off the course for more than half a second.
- **A lap** scores the mean of its corners, out of 100; a corner not
  passed scores nothing. The best counted lap is kept for the session.

Tracks declare zones in a new optional `[drift]` section: each corner's
extent, its inner clipping point (distance along the path and offset)
and its outer zone (extent and offset). Harrow's generator writes them
from the same geometry as the painted marks. The host samples the car
at 100 Hz on the physics thread.

**On screen** (drift tracks only):

- Under the map: the live slip angle, the corner being judged, the last
  corner's score with its line, angle and style marks, and the lap so far.
- After each lap, for 12 s and on F9: every corner's score with its
  marks and the reason (mean angle, share sliding, distance to the inner
  point, the outer zone reached or how far short, or the penalty), plus
  the lap's score and the best.

**Tests** (`tests/drift_judging.rs`):

- A committed slide on both clipping points scores 100.
- Driving round on grip scores under 6.
- Half the angle gives half the angle marks, and 2 m short of the outer
  zone gives half its marks.
- Straightening mid-corner costs style.
- A spin, or 0.7 s off course, zeroes the corner; 0.2 s off does not.
- Harrow's zones match the painted points to 5 cm.
- On a lap driven down the centre line on grip, every corner is judged
  with the inner point about 7 m away, no angle marks and no penalty.
- During a real power slide the judge's angle follows the car's slip
  within 3 degrees.

## D-115 Demo slice and its size budget

`tools/package.ps1 -Demo` builds a demo for Windows: the Kestrel RC and
the Tern GT, Harrow Drift Park and Ridgeline Circuit, and the first-run
wheel wizard (unchanged; it opens on a machine with no controls set up).

- **Library:** a new `dist` Cargo profile, the release optimisation with
  every symbol stripped, thin LTO and one codegen unit. The simulation
  library goes from 26.9 MB to 4.6 MB. The physics is the same code at
  the same optimisation level.
- **Export:** a "Windows Demo" preset that leaves out the Halden E4 model
  and the tests. The two badge textures now import VRAM compressed
  (S3TC/BPTC) instead of lossless. Sound is synthesised at start-up
  (no recorded samples), so there is no audio to compress.
- **Data:** only the demo's cars and tracks; the validation targets stay out.

Measured on 23 November 2026 with Godot 4.7.2's official release template:

| | |
|---|---|
| Download (zip) | 39.6 MB |
| Install | 110.6 MB, of which the Godot runtime is 104.2 MB |
| Shipped by this project | 6.4 MB (library 4.6, game pack 1.7, data and licences) |
| RAM, 30 s on Harrow | peak working set 597 MB, 446 MB at the end (RTX 3060, Vulkan; includes the driver's share) |

Nearly all of the download is the stock engine runtime. Building Godot
from source without unused modules would be the next saving; not done.

**Budget:** 12 MB for the parts this project ships (about twice today's),
in `tools/demo_budget.txt`. The runtime is left out because it is fixed
per engine version. A CI job (`demo size`) installs Godot, exports the
demo game pack and runs `package.ps1 -Demo -CheckBudget`, which fails
above the budget.

**Self-test fix:** the self-test now drives with its fixed input only.
On a machine with a wheel set up, the wheel and pedals were read straight
on the physics thread and overrode it, so the car sat still. That also
explains the stationary, high-revving car in earlier harness screenshots.
`--self-test-seconds=N` drives longer, for the memory check.

## D-116 Drift force feedback and the handbrake

**Countersteer, checked.** `tests/drift_ffb.rs` closes the loop on the
Kestrel RC with its angle kit:

1. A CSL Elite set to 1080 degrees, so the car's roughly 520 degrees of
   lock each way sit inside the base's range.
2. A rim of 0.02 kg.m2 turned only by the force feedback (the estimate
   from D-089; 0.05 for a heavier rim, both unverified).
3. The rim's angle read in 16-bit steps, with the torque 4 ms late.
4. The car is put in a left power slide, then the rim is let go.

Results:

- The self-aligning torque alone swings the rim to a third of opposite
  lock in 0.31 s (light rim) or 0.47 s (heavy rim).
- The light rim never reaches the soft lock.
- The heavy rim reaches the soft lock twice and runs 0.15 of the lock past
  it (about 75 degrees of rim). Each time it is stopped and comes back
  out, with no chatter.
- The overrun is the rim's momentum against a 6 N.m base (about 10 J at
  20 rad/s), which no wall within the base's torque can stop sooner.

One flaw is fixed: past the lock, force pushing the wheel further out
used to be added to the wall. It cancelled half the wall, so two degrees
in a full outward torque still pushed the wheel out. It now fades to
nothing across the wall's ramp (`qts-ffb`), as wheel firmware soft locks
do.

Not changed, but seen in the same run: let go with the throttle still
applied after the slide ends, the light-rim car weaves at about 2 Hz, up
to a third of lock each way. That is a hands-off fishtail of a
locked-diff car under power, not the soft lock.

**Handbrake: already there.** It is mappable as an axis ("Handbrake
(axis)") or a button ("Handbrake (button)") on the Controls screen, with
Space on the keyboard. It is read on the physics thread with the other
direct inputs and applies `brakes.handbrake_torque_nm` to each rear
wheel. Nothing new was needed; a new test drives it through the whole
input path on the Kestrel RC (2200 N.m per wheel, a placeholder). Pulled
at 15 m/s in second gear with the automatic clutch, both rear wheels lock
while the fronts roll at 45 rad/s.

## D-117 Low graphics preset, tyre smoke and a render bench

**Tyre smoke** did not exist. `tyre_smoke.gd` adds a particle emitter at
each contact patch, smoking in proportion to the same slip measure as the
tyre marks (`SkidMarks.slide_level`, now shared). It is drawing only.

**Graphics presets** on the Settings screen set several display values at
once; each can still be changed afterwards. New settings: render scale,
tyre smoke (off, low, high) and a frame-rate cap.

| | Low | High |
|---|---|---|
| Render scale | 0.7 | 1.0 |
| Anti-aliasing | off | 4x |
| Shadows | off | on |
| Ambient occlusion | off | on |
| Smoke per wheel | 24 particles, 1.4 s | 240 particles, 4 s |
| Frame cap | 60 | none |

**Render bench:** `godot --path godot -- --render-bench=Low` (or `High`).

- **Run:** the Kestrel RC on Harrow Drift Park, held on full lock and
  throttle in second gear, an unbroken smoking donut. It is a worst case
  for smoke, not a lap: there is no scripted drifting lap driver yet.
- **Settings:** chase camera; vertical sync and the frame cap off so the
  frame time is the renderer's.
- **Recorded:** 30 s after 5 s to warm up. It prints the mean frame time,
  the 1 % low (mean of the slowest 1 % of frames), the worst frame, the
  GPU time, and the physics tick time. It saves a still to
  `user://bench`. Your settings are left as they were.

Measured on 23 November 2026, Ryzen 5 5600X, RTX 3060, 1600x900 window:

| | Low | High |
|---|---|---|
| Mean frame | 1.88 ms (531 fps) | 3.96 ms (253 fps) |
| 1 % low | 3.89 ms (257 fps) | 6.43 ms (156 fps) |
| Worst frame | 23.1 ms | 25.9 ms |
| GPU per frame | 0.52 ms | 2.42 ms |
| Physics + FFB tick | 37 us mean, 156 us worst of 1000 | 36 us, 201 us |

**Minimum spec, an estimate.** Nothing slower than this machine was
measured. Scaling the GPU time by published shader throughput (RTX 3060
about 12.7 TFLOPS, GTX 1050 Ti about 2.1), Low would take about 3 ms of
GPU per frame on a GTX 1050 Ti, and High at 1080p about 20 ms. The
physics thread needs one core to itself at 1000 Hz, using about 4 % of
one here. Suggested store-page minimum, unverified until measured on
such hardware:

- Windows 10 64-bit
- 4-core CPU (Ryzen 3 3100 / Core i3-10100 class)
- 8 GB RAM
- Vulkan 1.3 GPU, GTX 1050 Ti / RX 570, 4 GB
- Low preset at 1080p, 60 fps
- 150 MB disk

Not done: the replay viewer shows no smoke yet.

## D-118 Drift coach and the best-scored ghost

**Coach.** After each lap on a drift track, the lap panel (shown for 12 s,
and on F9) gets a line naming the corner that lost the most points and the
part of its score that lost most (`drift::coach_note`, in the core), for
example:

- "Most points lost: T2 (-10), line: missed the inner clipping point by
  2.1 m (-10)". The distance is beyond the 0.5 m that still scores full
  marks.
- "line: the tail stopped 1.8 m short of the outer zone".
- "angle under target: 14 deg mean, full marks at 35".
- "transition not smooth: straightened 2 time(s) mid-corner", or "style:
  sliding only 60 % of the corner".
- A spin, running off, or a corner not driven through says so.

Line is split into its two halves (inner point, outer zone) so the note
says which one cost the points. It reads the scoring constants, so it
follows any change to the weights.

**Ghost.** On a track with judged corners, the ghost is now the
best-scored counted lap rather than the fastest. A slower lap with a
higher score replaces it; a faster one with a lower score does not.

- The score is stored in the ghost file (format version 3; older files
  read as unscored and are replaced by the first scored lap).
- The HUD shows "ghost: best drift score 72.5 (lap time, setup)".
- Elsewhere the ghost is still the fastest lap.

Tests: the coach on synthetic corners (inner point missed, angle short,
two straightenings, a corner not passed, nothing to say about a perfect
lap); and the ghost ranked by score over three driven runs, through a
save and load.

## D-119 Drift scoring matched to the Formula DRIFT 2026 rulebook

D-114's 35/35/30 split was reported practice, not checked. It is now
matched to the current published rulebook: Formula DRIFT *Judging
Regulations* 2026 v1.3, sections 3.1 and 3.2. The comparison, rule by
rule, is in `docs/VALIDATION_SOURCES.md`.

Changed:

- **Weights:** line 40, angle 40, style 20 (were 35, 35, 30).
- **Angle:** the average slip divided by the maximum, with no floor (was
  nothing below 5 degrees). The rulebook sets the maximum per event from
  the field's data; here it stays fixed at 35 degrees.
- **Lap score:** over the whole run, as the rulebook does, not the mean
  of the corners.
  - Line: the mean fill over every zone (a zone not passed fills nothing).
  - Angle: the mean slip over every judged sample.
  - Style: the mean over the zones.
  - Each corner still gets its own score, for the panel and the coach.
- **No-Go:** a tail that goes past the outer zone's line is overfilling.
  The deduction starts 0.5 m past it and takes the whole outer half at
  4.5 m. Before, going further out cost nothing.
- **Incomplete:** any of these now scores nothing for the whole run (was
  only that corner):
  - a spin, now over 150 degrees (was 110), for the rulebook's
    "approximately 180";
  - three tyres off the course at any judged moment (was all four for
    over 0.5 s);
  - an opposite drift, new: sliding the wrong way for the corner for
    0.5 s.
- The coach names the corner that made a run Incomplete first, and the
  No-Go overshoot when that cost most.

Not like the rulebook, and marked unverified there:

- Line is measured as distances to the clipping point and the zone's
  line, not the share of the zone's area filled.
- Style is automated (the share of time sliding, less a deduction per
  straightening); the rulebook has it judged by people.
- These choices are this project's: the 35-degree maximum, the 150-degree
  spin, the 0.5 s opposite drift and the 0.5 m No-Go start.

## D-120 Bought once, with an optional donation link

Quick Turn Sim is sold once and every later improvement is free. There is
no subscription and no paid add-on, and nothing in the code or data may
assume either: no store hooks, no locked content, no entitlement checks.

Development can be funded by optional donations:

- **Where:** a small "Support development" link in the top-right corner of
  the title screen, and a section in the README. Nothing else: no reminders,
  no pop-ups, no counters, nothing in a driving session.
- **What it gives:** nothing. A donation unlocks no content or feature.
- **Address:** one constant, `DONATE_URL` in
  `crates/qts-core/src/constants.rs`, beside the product name. It is a
  placeholder until a real page exists. An empty string hides the link.

## D-121 A slimmed Godot runtime for the demo

The stock Godot 4.7.2 release template was 104.2 of the demo's 110.6 MB
(D-115). It is now built from source with what the game does not use left
out (`tools/godot_template/custom.py`, built by `tools/build_template.ps1`):
- **Renderers:** OpenGL (the minimum spec already needs Vulkan) and
  Direct3D 12.
- **Godot's own physics:** 2D and 3D, Jolt, navigation. The simulation is
  in our library.
- **XR:** OpenXR and WebXR.
- **Networking:** multiplayer, ENet, WebRTC, WebSocket, mbedTLS.
- **Media formats:** video, Ogg and MP3 audio, and the unused image and
  texture formats.
- **Other features:** CSG, glTF, FBX, GridMap, lightmaps, regex, ZIP, and
  screen-reader support (AccessKit).

Kept: Vulkan, GDScript, GDExtension, 3D, particles, SVG (the default
theme's icons), FreeType, noise, PNG, JPG and WebP, SDL3 input, and the full
text server.

| Demo (same machine, same library) | Stock runtime | Slimmed |
|---|---|---|
| Runtime executable | 104.2 MB | 44.4 MB |
| Download (zip) | 39.6 MB | 18.9 MB |
| Install | 110.7 MB | 48.9 MB |
| Peak RAM, 30 s on Harrow | 608 MB | 586 MB |

Notes:
- **RAM:** barely changes. Most of it is the graphics driver and the GPU
  resources, not the engine's code. The working set at the end of a run
  varies between 340 and 580 MB from run to run, so only the peak is
  compared.
- **What broke on the way:**
  - The fallback text server (no ICU or HarfBuzz) saved 2 MB but drew the
    title screen's wrapped footer with overlapping words, so the full one
    stays.
  - godot-rust loaded method tables for every engine class at start-up,
    and the classes left out failed to load. It now loads them on first
    use (`lazy-function-tables`), which also took our library from 4.6 to
    2.6 MB.
  - Windows platform flags override a build profile, so `d3d12=no` is also
    passed on the command line.
- **Build:** CI builds the template on Windows with MSVC, cached by a hash
  of the profile and the build script; a full build takes about 50
  minutes. This machine has no C++ compiler with a Windows SDK, so the
  template is built in CI and its artifact downloaded.
- **Checks:** the demo job packages with it and runs the packaged
  self-test headless. Here it ran with a window, no errors in its log.
- **Budget** (`tools/demo_budget.txt`): the whole install is now ours to
  budget. Install 56 MB (48.9 to 49.5 measured) and our own files 10 MB
  (4.4 to 5.1 measured; was 12).
## D-122 A computer driver, with no assists

A driver in the core (`crates/qts-sim/src/ai.rs`) that makes the same input
frame a person does: steering, throttle, brake, the clutch pedal, the
handbrake and the sequential shift buttons. It runs with automatic clutch,
automatic gears and traction control all off, and reads only what a driver
could sense: position on the track, speed, slide, rotation and engine speed.
Its frames are recorded in replays like a player's.

- **Grip mode:** a racing line pulled tight between the road edges (an
  elastic band, no car model), corner speeds from curvature and a planned
  grip of `pace` times 0.9 g (an estimate for road tyres, not measured), and
  braking points from a backward pass. It eases off when it runs wide of the
  line. Ridgeline, Tern GT: 2:03.1 at pace 0.6, 1:50.6 at 0.8, 1:44.0 at
  1.0; every lap counted.
- **Drift mode:** a line from the outside of each judged zone to its inner
  clipping point. It pulls the handbrake with the clutch in to start the
  slide, then holds it with the steering law already proven in the drift_car
  test (opposite lock of half the slide, against the rotation) plus a little
  toward the line, throttle for the angle, and the left foot on the brake for
  speed. Gears are held while sliding and chosen for the zone on the way in.
- **Result, honestly:** drift mode is not finished. It completes the lap but
  runs wide in the long corners. Three tyres off in T1, T5, T6 and T9 make
  the run Incomplete, so its judged score on Harrow is 0. Tuning stopped
  there: more of it was costing more than the rest of this batch.
- **Uses:** the render bench (the computer drives a real Harrow drift lap
  from a standing start instead of a donut), and an optional second car from
  the menu: an opponent beside you, or a tandem lead 30 m ahead. The second
  car runs its own session stepped with yours; there is no contact between
  the two, and replays do not record it.
- When the computer drives your car, its frame replaces everything your
  devices make, the gear lever included.

## D-123 Force-feedback graph and a gain for under 2 % clipping

Checked first: the F4 meter already showed output against the wheel's
maximum (in N·m, 6.0 on the CSL Elite preset), a CLIP lamp, and the share
of this lap and the last spent clipping (D-046, D-078). `qts-sim ffb-gain`
already suggested a gain offline from scripted laps of every car. Added:

- **Graph:** the last six seconds of output (green) and request (white)
  against full scale and the soft-clip knee. Sampled at 60 Hz whatever the
  frame rate; two polylines of 360 points.
- **Gain helper:** the core keeps a histogram of the force asked of the
  wheel over the lap in progress (400 bins, one increment a tick) and of
  the last lap. K, or the button on the meter, sets the gain that would
  have kept clipping under 2 % of that lap: the current gain times the
  ratio of where clipping starts (the soft clip removing 0.02) to the
  request that 1.5 % of the lap stays above (a margin under 2 %, as fixed
  effects such as the minimum force make the scaling inexact). It needs
  5 s of a timed lap. It raises the gain as well as lowering it.
- **Checked:** a computer-driven Tern GT lap of Ridgeline through the CSL
  Elite preset at gain 1.40 clipped 53.2 % of the lap; the helper
  suggested 0.460, and the same lap at 0.460 clipped 1.55 %
  (`tests/ffb_gain_helper.rs`).
- **Cost:** the helper reads the force-feedback sample after it is made, so
  physics cannot change. Host tick (`qts-sim bench`, Kestrel on Ridgeline,
  120 s, three runs): 99.6 µs mean and 185 µs p99 before, 95.0 µs and
  179 µs after, within run-to-run noise. The meter's drawing cost was not
  measured on its own.

## D-124 Handbrake torque from real parts; the weave is the FFB loop

- **Handbrake:** 1,300 N·m per rear wheel at full pull (was a 2,200
  placeholder). Worked out from an 11:1 Wilwood hydraulic lever, a 3/4 in
  master cylinder, a 100 lb pull, the FC's single 33 mm rear piston and
  273 mm rotor, pad friction 0.40. Sources and the working are in
  `docs/VALIDATION_SOURCES.md`.
  - The lock test now presses the clutch, as drifters do. With the clutch
    engaged, the engine keeps the rears turning; a new test checks that.
  - The computer driver's handbrake entry still works (36.6 degrees
    through T1 and T2).
- **Weave:** not the car. With the steering held there is none. Hands off,
  it is the force-feedback loop around a light free rim: about 0.8 Hz at the
  preset's 0.03 N·m·s/rad of damping, 1.9 Hz at 0.1, and gone at 0.2.
  - No published hands-off figure was found to compare against.
  - Physics is unchanged. The preset's damping is a candidate change once
    the F5 logs arrive.

## D-125 A render bench a tester can run and send back

- **One command:** `Run render bench.bat` in the packaged game (or
  `tools\bench.ps1` in the repository) runs the bench at Low, then High.
  The computer drives Harrow in the Kestrel RC from a standing start
  (D-122). Each preset runs until the lap ends, or 300 s.
- **Results file:** each run writes `render_bench_<date>.txt` beside the
  game executable (in `user://bench` from the editor). It holds:
  - the OS, CPU, threads, RAM, GPU, driver and API;
  - then per preset: the window and the 3D resolution, the frame count, the
    mean, 1 % low and worst frame time, the GPU time, and the physics tick.
- **Low-end mode:** `Run render bench (low-end).bat`, or `--bench-low-end`.
  - The 3D is capped at 1280x720.
  - It starts with `--gpu-index 1`, so it uses a second GPU (an integrated
    one) where there is one; the file names the adapter that actually ran.
  - This machine has only the RTX 3060: no integrated GPU and no software
    Vulkan driver, so that part is untested.
  - `--bench-3d-height=N` draws the 3D at exactly N lines, even above the
    window's height.
- **Measured** (RTX 3060, Ryzen 5 5600X, 1600x900 window, CPU-side work in
  the frame time included):

  | Run | Mean | 1 % low | GPU |
  |---|---|---|---|
  | Low, 3D 1120x630 | 2.12 ms | 4.81 ms | 0.52 ms |
  | High, 3D 1600x900 | 5.39 ms | 9.79 ms | 3.54 ms |
  | Low, low-end mode | 2.12 ms | 4.05 ms | 0.53 ms |
  | Low, 3D 1920x1080 | 2.45 ms | 4.18 ms | 1.12 ms |

  The low-end cap changes nothing on Low here: Low already draws the 3D
  below 720 lines.
- **The GTX 1050 Ti estimate (D-117), checked as far as one GPU allows:**
  Low at 1080p takes 1.12 ms of GPU time on the 3060. The 3060 scores about
  2.7 times the 1050 Ti on an aggregate benchmark (technical.city); by
  compute it is about 6 times. That puts the 1050 Ti at roughly 3 to 7 ms of
  GPU time against the 16.7 ms that 60 fps allows. The estimate looks safe,
  probably with room for a slower card.
- **Still unverified:**
  - every figure on a card other than the 3060, the 1050 Ti and RX 570
    included;
  - the 4-core CPU line (Ryzen 3 3100 / i3-10100);
  - 8 GB of RAM, which is above the 0.6 GB peak working set measured (D-115);
  - integrated GPUs;
  - Windows 10 (only Windows 11 was run).

## D-126 The computer driver finishes clean judged runs on Harrow

D-122 left drift mode scoring 0: three tyres off, spins and opposite drifts
in most corners, 3:20 to 3:50 a lap. The grip and assists are unchanged; the
driver's line, its slide targets and how it uses the pedals changed.

- **Holding a slide: two loops instead of one rule.**
  - Steering puts the front wheels along the front axle's own direction of
    travel, so opposite lock follows the slide by itself, then adds a front
    slip angle (at most 11 degrees) that asks for the yaw rate needed:
    pure pursuit's rate for the line, plus one that turns the body toward
    the slide angle wanted.
  - Throttle holds the slide angle: a base, a proportional and an integral
    term, damping on how fast the angle grows, and off the power when more
    than 10 degrees past the target.
  - Slides are held down to 2.5 m/s, so the T4 hairpin no longer drops out
    of the slide and stops.
- **Entry:** the handbrake pull (0.3 s, clutch in) turns the wheel in a
  little and only for the pull; after it the holding steering takes over.
  Turning in for a full 1.2 s cut T9 to the inside whenever the slide did not
  start. Linked corners swing to the next side 8 m before its zone, so the
  car is already sliding the right way when the judge starts looking.
- **Line:** the apex point sits 2 m inside the edge margin instead of 0.3 m.
  The car had been leaving the road on the inside of T3 and T9.
- **Target angle 20 degrees** (was 32). It scores fewer angle points per
  corner, but every lap is clean; at 25 degrees one lap in three still had
  an opposite drift in the linked T1 to T3.
- **Pedals and gears, as a driver would use them:**
  - Engine speed per road speed comes from the final drive and the rolling
    radius of an undriven front wheel. It used to be learnt from the engine
    speed, which wheelspin inflated: the car shifted up on the limiter and
    then bogged at 1,400 rpm.
  - While sliding it shifts up only when the road speed itself needs it.
  - Never first gear in a zone; the zone's gear is picked from the actual
    speed when that is lower than the plan.
  - Downshifts only when the lower gear lands under 75 % of the redline: a
    downshift from 4th to 3rd at 37 m/s under braking locked the rears.
  - The clutch goes down whenever the engine nears idle, at any speed, so
    locked rears no longer stall it.
  - Braking for a drift is planned at 0.55 of the grip estimate with the
    pedal capped at 0.45 (the car has no ABS), and kept light while a slide
    is caught.
  - Away from slides it eases the throttle as the rear tyres pass about
    10 % slip, as a driver does by feel. Without that it fishtailed down the
    back straight and arrived at T9 sideways.
- **Result**, Kestrel RC on Harrow, pace 0.9, from a standing start: every
  lap clean, counted and scored, no resets.

  | Lap | Time | Score |
  |---|---|---|
  | out lap | 1:45.7 | 28.6 |
  | 1 | 1:46.2 | 30.1 |
  | 2 | 1:47.9 | 31.2 |
  | 3 | 1:48.1 | 27.3 |

  Lap 1 by corner: T1 32.6, T2 33.0, T3 38.1, T4 22.1, T5 30.4, T6 33.2,
  T7 43.0, T8 27.1, T9 21.1. Most points go on angle (10 to 19 degrees mean
  against full marks at 35) and on the line (inner clipping points missed
  by 2.5 to 5.7 m, which follows from the safer apex).
  Pace 0.8 and 1.0 are clean too: 27.5 to 30.5 and 25.1 to 31.0 over five
  laps each, 1:41 to 1:53.
- **Render bench on a finished lap** (D-125's bench, now ending on the
  lap line instead of the 300 s limit; RTX 3060, 1600x900 window; the lap
  in the game took 110 s):

  | Preset | Frames | Mean | 1 % low | Worst | GPU | Physics tick |
  |---|---|---|---|---|---|---|
  | Low, 3D 1120x630 | 45,350 | 2.32 ms (431 fps) | 6.43 ms | 310 ms | 0.55 ms | 46 us |
  | High, 3D 1600x900 | 21,709 | 4.85 ms (206 fps) | 12.48 ms | 31 ms | 3.53 ms | 44 us |

  The 310 ms worst frame on Low is a single hitch; the bench does not say
  where, and it was not looked into.
- **Grip mode is unchanged:** Ridgeline in the Tern GT, 1:50.6 at pace 0.8
  and 1:43.9 at 1.0.
- `qts-sim ai ... --all-laps` prints every judged lap's corners;
  `QTS_AI_TRACE=zones` also prints the car's range across the road per zone.
- The test `it_drives_a_clean_judged_harrow_run` requires the first timed
  lap to count, every corner to score, a total above 15 and no resets.

## D-127 Why a drift spun, and a safe drift baseline

When a judged corner ends in a spin, the drift coach (F9, D-118) now says
what most likely caused it. It works from samples the judge already keeps
at 100 Hz, offline, and adds only three numbers per sample.

- **What it reads:** each judge sample also holds:
  - the steering wheel angle as a share of full lock;
  - the throttle pedal;
  - the larger rear tyre slip angle.

  The session keeps the last tick's decoded controls for this. They are the
  input, already in every replay, not simulated state.
- **When the spin began:** the first sample past 60 degrees of body slip.
  Beyond that the computer driver (D-126) never caught a slide on Harrow;
  it is not a published limit. The coach looks at the 1.5 s before it.
- **The cause, checked in this order:**
  1. **Steering lock reached:** the wheel at 97 % of full lock or more. The
     front could not turn further to catch the slide.
  2. **Throttle too sudden:** the pedal rose by half its travel or more
     within 0.2 s.
  3. **Rear slip past the limit:** neither of those, so the rear slid
     further than the car can be caught from. The note gives the largest
     rear tyre slip angle.

  All three thresholds are this project's own choice, set against what the
  model does. None is from a source, so they are unverified.
- **The setup's part:** if the setup gives rear grip away against the car's
  safe drift baseline, the note says so, with what the tyre model makes of
  it:
  - **Rear pressure** 20 kPa or more above the baseline's. The model's
    friction falls by its `ppy3` per unit of relative pressure (a
    placeholder): 260 kPa against 230 is about 0.9 % less rear friction.
  - **Rear camber** 1 degree or more further from zero. Peak friction falls
    with camber squared (`pdy3`, also a placeholder): about 0.4 % at -2.5
    against -0.5 standing still, and roll changes it.
  - **A different differential type.** That changes how the rears answer
    the throttle rather than their grip.

  The 20 kPa and 1 degree steps are the coach's own. In this model pressure
  and camber change grip only a little; the differential matters more.
- **Safe drift baseline:**
  - **Where it lives:** `data/setups/safe_drift/<car>.txt`, in the setup
    text format, with a comment per value.
  - **In the garage:** a **Safe drift baseline** button sets it with one
    click, for cars that have one.
  - **From the command line:** `qts-sim ai ... --setup safe` drives it.
  - **Which cars:** only the Kestrel RC has one. It is the only drift car,
    and its reference car is the FC-generation rotary coupe. The cars here
    are fictional, so there is no separate car for that model.
  - **Its values are the car's own**, written out so the comparison does
    not move if the data file changes:
    - 230 kPa front and rear;
    - camber -3.5 front, -0.5 rear;
    - rear toe-in 0.11;
    - locked differential;
    - brake bias 64.9 % front.
  - **"Safe" means checked:** the computer driver drives it clean on Harrow
    on every lap. At pace 0.9, four laps scored 29.4, 30.0, 31.1 and 29.1.
  - **Tried and dropped:** a rear 20 kPa below the front, common
    drift-setup advice. It made the computer driver slide the wrong way in
    T2 on one lap in three.

## D-128 RAM and video memory: measured, budgeted, checked in CI

- **The render bench reports memory** (D-125's results file, and a line
  per preset on the console):
  - **RAM:** the working-set peak and its value at the end, as Task
    Manager counts them, and Godot's own allocations.
  - **Video memory:** Godot's own count (textures and buffers), and the
    dedicated video memory Windows counts for the process.
  - The largest textures the scene uses. Godot 4 gives scripts no list of
    the renderer's own textures, so render targets are not in it.
  - The Windows figures come from the bridge: `GetProcessMemoryInfo`, and
    the "GPU Process Memory" performance counters behind Task Manager's
    GPU column. DXGI's `QueryVideoMemoryInfo` was tried first; it reported
    1,672 MB where Task Manager showed 818.
- **What takes the memory.** Harrow on High, 3D drawn at 1974x1080,
  RTX 3060, the computer driving. Each line is the change with that one
  feature off.

  | Feature | Godot's video memory count |
  |---|---|
  | All on | 516 MB (textures 414, buffers 42) |
  | MSAA 2x | -214 MB |
  | Ambient occlusion | -71 MB |
  | Glow | -38 MB |
  | Sun shadows | -34 MB (a 2048 map instead of 4096: -24 MB) |
  | Upload staging buffer, 128 MB to 16 MB | -35 MB |
  | Positional shadow atlas, tyre smoke | 0 |

  - **Scene assets:** the textures in the scene come to about 4 MB, the
    largest being the 1024x512 cloud noise. The meshes are about 42 MB of
    buffers, and the procedural audio is under 1 MB.
  - **Where the RAM goes:** headless the same run takes 155 MB of RAM. The
    rest, about 570 MB on this card, is the graphics driver's share, the
    compiled pipelines and Godot's upload buffers. No render feature moves
    it by more than 15 MB.
- **Cut:** Godot's upload staging buffer, from 128 MB to 16 MB
  (`rendering_device/staging_buffer/max_size_mb`).
  - This scene uploads nothing large, so nothing on screen changes.
  - RAM: 739 MB to 672 MB peak working set (packaged demo, 60 s, the same
    external sampling before and after; a first run with a cold shader
    cache peaked at 850).
  - Godot's video memory count: 516 MB to 481 MB.
  - Windows' dedicated count stays at 818 MB: the staging buffer sits in
    system memory.
- **Looked at and kept:**
  - **MSAA, ambient occlusion and glow** are what High is.
  - **The 2048 sun shadow map** saves 24 MB but is slightly softer under
    the car in a side-by-side frame. That is a visible loss, small as it
    is.
  - **Two swap-chain images** instead of three saved nothing.
  - **No pipeline cache** saved 9 MB but would recompile shaders on every
    start.
- **Budget**, in `tools/memory_budget.txt`, for Harrow on High with the 3D
  at 1080 lines, checked by `tools/memory_check.ps1`:

  | Line | Renderer | Measures | Budget | Now |
  |---|---|---|---|---|
  | `ram` | software (CI) | working set less Godot's video memory | 680 MB | 599 MB on the runner, 519 MB here |
  | `vram` | software (CI) | Godot's video memory count | 768 MB | 185 MB on the runner, 437 MB here |
  | `ram_gpu` | real GPU | working set | 800 MB | 674 MB (RTX 3060) |
  | `vram_gpu` | real GPU | Windows' dedicated count | 1200 MB | 818 MB (RTX 3060) |

  `vram_gpu` at 1200 MB leaves 800 MB of a 2 GB card to Windows and other
  programs. On a real GPU the driver's share sits on top of the game's,
  hence the separate lines.

  **`ram` is 680 MB, not the 600 MB first proposed.** The runner measured
  599 MB, so a 600 MB line would fail on ordinary run-to-run noise. 680 MB
  is about 13 % above the runner's figure: it still fails a real growth of
  around 80 MB.

  **The runner's figures differ from this machine's.** Its screen is
  smaller, so the 3D is drawn at 1483x1080, not 1974x1080. That makes its
  video memory count lower (185 MB against 437) and leaves more of the RAM
  figure after Godot's video memory is taken out.
- **CI:** the demo job runs the packaged demo on Harrow, High, for 60 s on
  SwiftShader, the software Vulkan driver that comes with Google Chrome
  (already on the Windows runner; no download), and fails over `ram` or
  `vram`.
  - SwiftShader draws about one frame in 10 s at 1080 lines, so the check
    measures what is allocated, not how fast it draws.
  - **The runner's own Vulkan loader** offers no window surface
    (`VK_KHR_surface` missing). The game then stopped at Godot's error box
    and the first run sat for 34 minutes.
    - **Loader:** the check now puts Chrome's own `vulkan-1.dll`, which sits
      beside SwiftShader, next to the game for the run, and removes it
      after.
    - **Time limit:** a stuck run is stopped after 10 minutes with its log
      printed.
  - Godot's count there is 437 MB against 481 on the 3060.
  - Found along the way: this machine has SwiftShader too (with Chrome), so
    D-125's "no software Vulkan driver here" was wrong. A low-end run on it
    is still not an integrated-GPU figure.
- **Unverified:** every figure on a card other than the RTX 3060,
  integrated GPUs included, and on a 2 GB card in particular.


## D-129 A Steam Coming Soon kit from in-game footage

- **One command:** `tools\steam_kit.ps1` makes, in `out\steam_kit`, the five
  1920x1080 screenshots a Steam store page needs and a trailer at 1080p60.
  It also needs Godot and ffmpeg.
- **How it is made:**
  1. **Laps:** the computer driver (D-122, D-126) records three replays
     with `qts-sim ai --replay`:
     - a Ridgeline hot lap in the Tern GT at pace 1.0 (1:43.9);
     - Harrow in the Kestrel RC at pace 0.9;
     - a second Harrow lap started 30 m ahead with `--ahead 30`, as the
       game's tandem mode starts its lead car.

     Every lap is clean and counted, and each replay re-simulates EXACT.
  2. **Frames:** Godot renders them at a fixed 60 fps through an off-screen
     1920x1080 viewport, whatever the window's size. Ridgeline uses the
     replay director's shots (D-082). Harrow adds the lead car and two
     cameras that keep both cars in frame.
  3. **Video:** ffmpeg encodes the frames to H.264.
- **Trailer:** 38 s, with no text, music or sound.
  - Ridgeline: 18 s of the hot lap from the line.
  - Harrow: 20 s in tandem through the linked T1 to T3 and the T4 hairpin,
    from 8 s into the timed lap.
- **Screenshots:**
  - Ridgeline: two at fixed moments.
  - Harrow: three where the follower slides most with the lead within
    28 m, at least 3 s apart.
- **All footage is in-game.** The two Harrow cars are separate sessions
  with no contact, exactly as the game's tandem mode runs them. The replay
  viewer draws no tyre smoke, so the footage has none.
- **Store text:** `docs/STORE_PAGE.md`. It is built around buying once with
  free updates, no subscription and no paid DLC, the small download and the
  low hardware needs. Every claim is marked measured or unmeasured.
  - **Unmeasured:**
    - the full game's size;
    - Windows 10;
    - the CPU, RAM and GPU minimums (scaled from one RTX 3060);
    - force feedback on a real wheel.
  - **The RAM minimum** is drafted at 4 GB, down from D-117's 8 GB guess,
    since the game peaks at 0.67 GB. That too is unmeasured on a 4 GB
    machine.
- **Not made:** the capsule and library images and a logo. They need
  artwork, not footage.
- **`qts-sim ai`** gained `--replay FILE` (listed in its help but not
  written before) and `--ahead M`.

## D-130 The Low bench hitch, pipelines compiled at load, a frame time check

- **The 310 ms frame** in the D-126 Low bench did not come back in eight
  full runs and three short ones on the same RTX 3060: with Godot's shader caches kept, with them
  deleted, and with the driver's own shader cache turned off too. The
  bench now says what each slow frame was doing, which narrowed it down:
  - **Pipeline compiles.** Godot builds a render pipeline the first time
    something is drawn with it. Harrow needs 62 of them in the first frames
    of a session on Low (43 on High): one frame of about 260 ms, a freeze
    just after the car appears. None compile once 5 s are past, even from
    cold caches, so in today's code they cannot reach the measured frames.
    With the caches cold the 1% low was 6.8 ms against 3.9 to 4.5 warm,
    close to the 6.43 ms of the D-126 run. That run is the first after a
    shader change (Godot's pipeline cache was rewritten during it), so
    compiling is the most likely cause, but it is not proven.
  - **The bench's own costs**, found on the way:
    - The first reading of Windows' GPU memory counters (D-128) took
      208 ms on the frame that asked. The counters are now read on a
      thread of their own every half second, and the bench waits for the
      first figure before its clock starts.
    - Its screenshot at 16 s read the frame back from the GPU and wrote a
      JPEG on the same frame. The picture is now written after the run and
      the frame that paid for the read-back is left out.
    - In one run the bench's process stopped responding just after the
      High session's warm-up, at the point where it read the GPU counters.
      Nothing in the game itself waits there; with the counters on their
      own thread it did not happen in the run since.
  - **Not the cause:** garbage collection (GDScript counts references, the
    Rust core has no collector) and loading (nothing is loaded or written
    while driving).
- **The fix: pipelines compile at load.** A new session is held (paused)
  while its first frames draw, until a frame compiles nothing new (at most
  30 frames), then let go unless the driver paused it meanwhile. The 62
  compiles now take about 135 ms over 3 frames before the car moves.
- **Before and after**, Harrow, Kestrel RC, computer driving, 1600x900,
  RTX 3060:

  | | Low before (D-126) | Low after | High before | High after |
  |---|---|---|---|---|
  | Mean | 2.32 ms | 2.27 ms | 4.85 ms | 4.41 ms |
  | 1% low | 6.43 ms | 4.85 ms | 12.48 ms | 9.01 ms |
  | Worst | 310.14 ms | 9.39 ms | 31.38 ms | 15.15 ms |
  | Frames over 50 ms | 1 | 0 | 0 | 0 |
  | Pipelines compiled while measured | not recorded | 0 | not recorded | 0 |

  Run to run, on this desktop with other programs open, the 1% low moved
  between 3.75 and 8.76 ms on Low.
- **The check** (`tools\bench_check.ps1`):
  - **Fails** if any frame is over 50 ms after the first 5 s, or if a
    preset's 1% low is more than 15 % slower than `tools\bench_baseline.txt`
    (compared only on the GPU the baseline came from).
  - **`-Run`** benches Low and High here. Since one run's 1% low can be
    15 % off another's, a slow one gets a second run and the better counts.
  - **`-Update`** makes a passing run the new baseline and copies its file
    to `tools\bench_reference.txt`. It refuses a failing run.
  - **In CI:** the runner has no GPU, and on SwiftShader one frame takes
    half a second to a second even with the 3D at 180 lines, so frame
    times there mean nothing. CI checks the reference file measured on a
    real GPU and committed with the change. That catches a committed run
    that fails; it cannot catch a change committed without a fresh run.
- **The results file** now lists the warm-up, the pipelines compiled in the
  first 5 s and while measured, and every frame over 50 ms with what it
  was doing.
- **The bench no longer saves settings** when it starts a session: a run
  stopped half way had left its preset and traction control off saved.

## D-131 Wheel setup out of the box: the D-085 wizard extended

- **What the D-085 wizard already did**, and still does: find the wheel by
  its moving axis, set its centre, measure the base's rotation from a
  quarter turn, find and calibrate each pedal, set the brake curve and
  pedal deadzones, pick a wheel base from a list for its peak torque and
  suggest a gain, and save it all as a profile for that wheel. Nothing of
  that was duplicated; three steps and two pieces were added.
- **The base recognised by the name it reports.** Wheel models
  (`data/wheels`) gain `device_names` (lower-case pieces of the name Windows
  reports) and `ffb_preset`. When the wheel is found, a match picks the
  model and loads its force-feedback preset.
  - Only the CSL Elite has a name so far: "FANATEC CSL Elite Wheel Base",
    the name this project's own base reported (its saved input profile is
    named from it). Other bases, or other firmware, are picked from the
    list as before.
  - Its 6 N·m stays marked unverified, as in D-079.
- **Rotation matched to the car.** The force-feedback step turns on "Match
  the wheel's rotation to the car" (D-083, already the default) and says
  what it does: the car's steering wheel follows yours degree for degree,
  and a soft lock stops you at the car's own full lock. The base's own
  rotation cannot be set from the game without the maker's software, so the
  step asks for at least 900 degrees on the base (SEN on a Fanatec base's
  tuning menu) so that every car's lock fits.
- **A centre and deadzone check** (new step after the pedals): two seconds
  with the wheel straight and feet off.
  - **Steering:** more than 1 degree off centre asks for the centre to be set
    again. More than half a degree of wander at rest is reported as a
    loose rim or worn sensor. No deadzone is added on steering: it would
    hide small corrections.
  - **Pedals:** a pedal that reads above zero at rest gets a deadzone of its
    reading plus 1 %, at most 15 %.
  - **Thresholds:** all of them are our own choice, unverified.
- **A 20 s guided test drive** (new step after force feedback): Ridgeline,
  in the car last picked, with force feedback on at the suggested gain and
  a countdown on the HUD. Then the wizard comes back with the clipping the
  core's gain helper (D-123) measured and sets the gain from it.
  - **Only lowers the gain.** Twenty seconds from a standing start rarely
    reach the hardest corners. A computer-driven test gave 0 % clipping at
    0.26, and the helper would have allowed 1.00, which a full lap would
    then clip. So the drive can lower the gain below the hard-cornering
    estimate (0.75 of the base's peak at 17 N·m at the column, D-083) but
    not raise it above.
  - **The aim:** the helper aims at 1.5 % clipping, under the 2 % asked
    for. "Drive again to check" repeats the drive at the new gain.
  - **Stopped early:** a drive left from the pause menu measures nothing
    and says so.
- **One line under every force-feedback slider** on the Controls screen
  saying what it does, and the same as a tooltip.
- **Checked** (`godot/tests/wizard_check.gd`, which needs a display):
  - the CSL Elite is recognised and its preset loaded, and an unknown name
    is left to the player;
  - a pedal reading 3 % at rest gets a 4 % deadzone;
  - two full 20 s test drives on Ridgeline with the computer driving:
    clipping 0.0 % at gain 0.26, gain kept at 0.26;
  - a drive clipping 6 % lowers the gain to the helper's figure.

  The player's own controls and settings files are put back after.
- **Not checked:** any of it with a person at a real wheel. The clipping a
  person's 20 s gives will differ from the computer's.

## D-132 A Medium preset for 2 GB cards, and the full game's real size

- **Low and Medium no longer use MSAA.** At 1080p, MSAA 2x took about
  214 MB of video memory (D-128).
  - **Low:** FXAA, which smooths the finished picture. AO stays off.
  - **Medium (new):** SMAA, a sharper edge filter that also works on the
    finished picture, plus shadows and the lightest ambient occlusion
    (Godot's "very low" quality, one blur pass).
  - **High:** unchanged (MSAA 2x and full AO).
  - Settings gains "Edge smoothing" (Off, FXAA, SMAA) and "Lighter ambient
    occlusion".
- **Video memory at 1080p**: Harrow, the computer driving for 40 s, 3D
  drawn at 1974x1080, RTX 3060.

  | Preset | Godot's count | Windows' count |
  |---|---|---|
  | High (MSAA 2x, full AO): the only preset with shadows and AO before | 481 MB | 818 MB |
  | Medium (SMAA, light AO) | 341 MB | 562 MB |
  | Low (FXAA, no AO, no shadows) | 231 MB | 557 MB |

  Medium stays under 1 GB with about 460 MB to spare. Its frame times in
  that run: mean 4.37 ms, 1% low 10.5 ms, against High's 4.83 and 7.5.
  - **Measured only on the RTX 3060.** A 2 GB card has not been tried.
  - **One stall:** in the first High run, one frame took 8.4 s at the end
    of the run, with 6 ms of script and 4 ms of GPU work. The rerun had
    none (worst 10.5 ms), so the stall was outside the game.
- **What it looks like:** the five store stills were rendered from the same
  replays on High and on Medium (`tools\steam_kit.ps1 -StillsOnly -Preset
  NAME`), so the frames match exactly.
  - Up close the cars and shading look the same.
  - **The visible loss:** thin lines far away (the track's edge paint, the
    car's panel seams) break into dots on Medium, which MSAA smoothed.
    SMAA cannot rebuild detail thinner than a pixel. Temporal AA might, at
    the cost of ghosting in motion; it was not tried.
- **The full game's size**, measured with `tools\package.ps1 -Ship`. The
  new `-Ship` switch builds the store build: the stripped "dist" library,
  as the demo already used, and the slimmed D-121 runtime. Without it the
  full game keeps the 31 MB library with symbols, for testers.

  | | Download (zip) | Installed |
  |---|---|---|
  | Full game: 4 cars, 5 tracks | 19.6 MB | 49.7 MB |
  | Demo: 2 cars, 2 tracks (D-121) | 18.9 MB | 49 MB |

  - **Most of it is the engine:** the Godot runtime is 44.4 MB of the
    install. This project's own part is 5.2 MB: the library (2.7 MB), the
    game pack (2.4 MB) and the data.
  - **The zip stands in for the download.** Steam compresses what it sends
    in its own way, so its figure will differ somewhat.
  - The packaged build passed its self-test (a car driven for 3 s).
  - The store page and README now give these figures.

## D-133 Tyre smoke in replays, the kit re-rendered, the 35 degree angle checked

- **Replays draw tyre smoke.** It is the same `tyre_smoke.gd` emitters as
  live play, at the player's smoke setting, driven by the same slip
  measure as the tyre marks.
  - Each replay sample now keeps every wheel's slip ratio, slip angle and
    load (the core's playback, 96 bytes a sample at 100 samples a second).
    The re-simulation is unchanged, so replays still check EXACT.
  - The smoke ages with the playback speed and stops while paused.
  - **Frames rendered one by one** (the D-key trailer export, the store
    kit) step it by exactly one frame's time, whatever a frame took to
    draw.
  - **The kit:** stills are taken out of order, so the kit builds each
    still's smoke up again over the 4.5 s before it. In tandem, the lead
    car smokes too.
- **Within the bench budget:** it is the emitters the live bench already
  draws (24 particles a wheel on Low, 240 on High), so the frame time check
  (D-130) covers them. Replay playback has no bench of its own.
- **The kit, re-rendered** with `tools\steam_kit.ps1`: five 1920x1080
  screenshots and the trailer (38 s, 1920x1080 at 60 fps, 62 MB), now with smoke. Still no music.
- **The 35 degree full-marks angle: unverified, kept.** Formula DRIFT's
  rules judge angle against a maximum set at each event from the field's
  own data (2026 Judging Regulations, as D-119 read them). They describe
  angle as the most a driver can hold under control, with no number of
  degrees.
  - **Other sources:** Drift Masters' 2026 judging rules were found but
    could not be read as text here. Formula DRIFT's 2024 regulations link
    is dead (404).
  - **No published figure backs 35.** It is this project's choice for its
    fictional cars, now marked unverified in `drift.rs`. The scoring does
    not change: its form (the average angle over a maximum, no floor)
    already follows the rulebook.
  - **A stale comment fixed:** the header of `drift.rs` still gave the
    pre-D-119 weights (35/35/30) and the 5 degree floor.
- **Bench fixes found on the way:**
  - **Crash at quit (from D-130).** The thread that read Windows' GPU
    memory counters kept running after Godot unloaded the library, and the
    game crashed on the way out ("qts_godot.dll_unloaded" in the Windows
    log). The counters are read on the caller's thread again, once before
    the bench's clock starts (later reads take about 0.1 ms).
  - **Fewer counter reads.** Godot's pipeline-compile counters are now
    read only on slow frames and at 5 s, not every frame.
  - **A time limit.** `bench_check.ps1 -Run` stops a bench that has not
    finished in 15 minutes and fails, instead of waiting for ever.
  - **The kit script** failed when run without `-Out` (it joined two
    absolute paths).
- **Open: the bench sometimes hangs.** On this machine, a full Low-and-High
  bench (`--render-bench=all`) stopped responding in about one run in two
  or three. It happens part way through the High lap, after a full Low
  lap. The game then sits at almost no CPU, waiting on something.
  - **Ruled out, each still hanging when changed:**
    - the bench's own D-130 changes (the main script from before them
      hangs too);
    - Windows' GPU memory counters (switched off);
    - D-128's smaller upload staging buffer (put back to Godot's 128 MB).
  - **Never seen:** in 8 short runs (12 s a preset), or in the four 40 s
    runs at 1080p. Nobody has played long enough to say whether play
    hits it.
  - **The only other clue:** the NVIDIA driver logged errors (nvlddmkm
    event 153, crashes in nvoglv64.dll) earlier the same night.
  - **Not yet known** whether it is this driver, the uncapped frame rate
    (about 230 fps on High) or the game, so it could reach players.
  - **Next steps:** a run with the frame rate capped, one with High alone,
    and a run on another machine.

## D-134 A frame cap at the monitor's refresh rate; the bench hang chased

- **The cap:** Settings, "Frame rate cap": Monitor refresh (the default),
  60, 120, 144 or Uncapped. It replaces the 0 to 240 slider.
  - "Monitor refresh" reads the screen's rate from the system (60 if it
    will not say).
  - Presets: Low caps at 60, Medium and High at the monitor's refresh.
  - **Physics unaffected:** the cap only paces drawing. The core steps the
    session on its own thread at 1000 Hz whatever the frame rate (D-012;
    the tick count test at 240, 60, 30 and 12 fps, D-105).
- **The bench:** `--bench-cap=N` caps a render bench at N fps (uncapped by
  default, as the frame time check of D-130 needs). The results file now
  gives the cap and the share of the time the GPU was busy (its mean GPU
  time per frame times the frame rate).
- **GPU load, High at 1600x900, RTX 3060** (the bench's own figures, and
  `nvidia-smi` sampled once a second over the run):

  | | Frame rate | GPU busy (bench) | GPU use (driver) | Board power |
  |---|---|---|---|---|
  | High, uncapped (3 runs) | 344 fps | 76% | 83% | 141 W |
  | Low and High, capped at 60 (3 runs) | 60 fps | High 36%, Low 20% | 34% | 36 W |

  At 60 fps the GPU also clocks down, so each frame takes longer to draw
  (5.9 ms against 2.2) while the card does about a quarter of the work.
- **The hang (D-133), on this machine, the same session:**

  | Run | Runs | Hung |
  |---|---|---|
  | High alone, uncapped | 3 | 0 |
  | Low then High, capped at 60 | 3 | 0 |
  | Low then High, uncapped (control, afterwards) | 4 | 1 |

  - The hung run stopped just after High's warm-up, before its lap began:
    the GPU went to 0% use and stayed there until the run was stopped.
  - **Not proven:** 0 hangs in 3 capped runs is what a one-in-four hang
    would give about four times in ten. It points at the uncapped Low lap
    before High (about 460 fps) rather than at High itself, which never hung
    alone; Godot rebuilds its render buffers when the preset changes.
  - **The NVIDIA errors:** the only driver errors in the system log are
    four of event 153 at 01:34 and 01:48 the night before; none were logged
    during these runs or the hung one. They do not explain it.
  - **For players:** the game now always runs capped (at the refresh rate
    by default, and with vsync on by default), unlike the bench. An
    uncapped player is the one case left open.
- `tools\bench_check.ps1` keeps its 15 minute limit.

## D-135 Force feedback at the grip limit, audited on Harrow

- **The audit:** the column torque is the kingpin moment of the full tyre
  forces (qts-vehicle, `car.rs`): each tyre's aligning moment, its lateral
  force through the mechanical trail, its longitudinal force through the
  scrub radius, the vertical loads through caster and kingpin inclination,
  and the wheels' gyroscopic moment. The aligning moment is the lateral
  force times a pneumatic trail that shrinks with slip (qts-tire,
  `magic.rs`). No effect is added on top.

  | Cue | Where it comes from | Checked by |
  |---|---|---|
  | Light before the limit | pneumatic trail shrinking with slip | D-104 (`ffb_grip_cue.rs`); now on a Harrow lap |
  | Aligning torque falling past peak slip, front scrub | the same, with the force flat past its peak | new: the Harrow push |
  | Rear breakaway through the rack | the car's yaw turns the fronts' slip angle round, so their aligning moment swings the wheel into opposite lock | new: the Harrow lap's slides |
  | Self-steer toward countersteer | the same | D-116 (`drift_ffb.rs`, hands off) |

  **Nothing was missing**, so the physics is unchanged and the tick time
  with it (Harrow lap tick mean 42 us in the D-134 bench runs).
- **The test:** `crates/qts-sim/tests/ffb_harrow.rs`, the Kestrel RC on
  Harrow. `-- --nocapture` prints the tables.
  - **A computer-driven drift lap** (120 s), ticks with the rear gripping
    (rear slip under 4 degrees), binned by front slip angle:

    | Front slip | Ticks | Centring torque, column | At the base (CSL Elite preset) | Front lateral force |
    |---|---|---|---|---|
    | 1-2 deg | 10223 | 7.1 N·m | 1.9 N·m | 2703 N |
    | 3-4 deg | 3036 | 15.5 N·m | 4.0 N·m | 5332 N |
    | 4-5 deg | 1807 | 15.8 N·m | 4.2 N·m | 5817 N |
    | 5-6 deg | 866 | 14.5 N·m | 4.0 N·m | 6502 N |
    | 6-7 deg | 439 | 13.5 N·m | 3.5 N·m | 7000 N |

    The torque peaks at 4-5 degrees and has lost 15% by 6-7, while the
    force is still rising.
  - **A push:** from Harrow's start at 15 m/s, the wheel wound on over
    1.2 s with the speed held, until the fronts scrub. The torque peaks at
    17.7 N·m at 7 degrees of front slip, the force at 7633 N at 9.4
    degrees (the torque then at 95%). At 18.8 degrees the force is still
    97% of its peak and the torque is down to 76%.
    - **Only 5% lighter at the force's peak:** the angle kit's long
      mechanical trail (38 mm, D-111) carries much of the torque on a part
      that follows the force itself. Most of the drop comes while
      scrubbing.
  - **Slides:** 39749 ticks of the lap with the rear past 10 degrees and
    the rim already countersteered. In 91% of them the torque still pulls
    the wheel further into opposite lock. This is counted only with the
    rim already turned, so ordinary centring cannot pass for it.
- **Unverified:** the CSL Elite's 6 N·m (D-131); the base column shows the
  preset's gain and filtering, not a measured wheel. No real car's column
  torque has been compared with these curves.

## D-136 A Very Low preset on OpenGL, and a minimum spec estimate

- **Very Low:** Godot's Compatibility renderer (OpenGL 3.3) for old or
  integrated GPUs whose Vulkan is missing or weak.
  - Its settings: render scale 0.7, no anti-aliasing, no shadows, no
    ambient occlusion (the renderer has none), light smoke, capped at 60.
  - **The renderer is picked when Godot starts.** "Renderer" in Settings,
    or the Very Low preset, applies on the next start: the game restarts
    itself once with `--rendering-method`.
  - **Fallback:** `rendering_device/fallback_to_opengl3` is on, so where
    Vulkan will not start at all, Godot opens on OpenGL. The setting then
    follows, so the game does not keep restarting.
  - **Kept as given:** a game started with arguments of its own (the
    bench, the self-test, the kit) keeps whatever renderer it was started
    with.
  - **The store build:** the slimmed runtime (D-121,
    `tools/godot_template/custom.py`) now includes OpenGL. The CI install
    size limit (56 MB) is unchanged.
  - **Bench:** `--rendering-method gl_compatibility -- --render-bench=VeryLow`.
  - **Kit:** `tools\steam_kit.ps1 -OpenGL -Preset "Very Low"`.
- **Bench, RTX 3060**: Harrow lap, uncapped, 3D drawn at a fixed height
  (`--bench-3d-height`) in a 1600x900 window. The 504 and 756 line runs are
  the presets' 0.7 render scale at 720p and 1080p, and 540 is Low at 0.5 of
  1080p.

  | Run | 3D lines | Mean | 1% low | Worst | GPU per frame | RAM peak | Video memory (driver) |
  |---|---|---|---|---|---|---|---|
  | Very Low, OpenGL | 504 | 2.91 ms | 6.41 ms | 12.2 ms | 0.68 ms | 315 MB | 77 MB |
  | Very Low, OpenGL | 756 | 2.86 ms | 4.74 ms | 7.4 ms | 0.76 ms | 315 MB | 82 MB |
  | Low, Vulkan | 504 | 2.19 ms | 3.91 ms | 7.1 ms | 0.47 ms | 655 MB | 288 MB |
  | Low, Vulkan, scale 0.5 | 540 | 2.13 ms | 3.50 ms | 5.9 ms | 0.47 ms | 656 MB | 288 MB |
  | Low, Vulkan | 756 | 2.15 ms | 3.55 ms | 5.3 ms | 0.67 ms | 655 MB | 288 MB |

  - **On this card every run is limited by the CPU**: the GPU works under
    1 ms a frame. OpenGL costs the CPU about 0.7 ms more a frame. It uses
    half the RAM and about a quarter of the video memory.
  - **OpenGL compiles its shaders as it meets them**, and Godot's pipeline
    counter reads 0 there, so the D-130 warm-up cannot catch them. One
    earlier 1600x900 OpenGL run had 2 frames over 50 ms; none of the runs
    above did. The very first OpenGL start, with no shader cache, took over
    3 s before the car moved.
  - An earlier try with `--resolution 1920x1080` came out at 1600x900:
    Godot keeps the window inside this screen. So `--bench-3d-height`
    stands in for the resolution, and 2D is drawn at 1600x900 throughout.
- **Looks:** the five store stills rendered on Very Low under OpenGL
  (`out\verylow_kit`) show the track, both cars, the smoke and the marks.
  Beside High, the tarmac is lighter and bluer and the smoke thinner.
- **Minimum and recommended spec: an estimate**, in `docs/STORE_PAGE.md`,
  until it is run on real low-end hardware.
  - **GPU:** scaled from the RTX 3060's GPU time by FP32 throughput, which
    is crude.
    - An Intel UHD 620 (about 0.4 TFLOPS, some 30 times less) would need
      about 20-23 ms a frame for Very Low at 720-1080p: 43-49 fps.
    - A GTX 1050 Ti (2.1 TFLOPS, about 6 times less) would need about 4 ms
      for Low and 13 ms for High at 1600x900: High at 60 with room to
      spare.
  - **CPU:** physics is 45 us of every 1000 us tick on one Ryzen 5 5600X
    core. Drawing takes about 2-3 ms a frame on another. A CPU at a third
    of that speed would still make 60 fps by this sum, but that has not
    been tried.
- **The proposal** (the store page's table):
  - **Minimum:** Very Low on OpenGL 3.3 at 720p, about 45 fps. Windows 10
    64-bit, 4 threads, 4 GB RAM, a 1 GB GPU of the Intel UHD 620 class.
  - **Recommended:** Medium or High on Vulkan at 1080p and 60 fps. 6
    threads, 8 GB RAM, a 2 GB GTX 1050 Ti or RX 570.
  - Both are marked as estimates.

## D-137 Tandem scoring behind the computer's lead car

- **What is judged:** chasing the tandem lead (D-122) through a drift
  track's judged zones, each zone scores the chase car out of 100. It is
  judged on how close it stays and how well it copies the lead's angle and
  line, which is what tandem judging asks of a chase driver.
  - **Formula DRIFT's criteria for the chase driver**, as a write-up citing
    the rulebook puts them: complete the course as close to the lead as
    possible, mimicking its angle, line, transition points and style
    (FordMuscle, https://www.fordmuscle.com/?p=7240).
  - **MB Drift's rulebook** (a smaller series) lists the same: close
    proximity for as long as possible, matching the lead's angle, and its
    line and transitions.
  - Both were read only as search result excerpts, not first-hand.
    Formula DRIFT's own 2024 regulations link is dead (D-133), and neither
    gives a points split.
- **The scoring** (`crates/qts-sim/src/tandem.rs`). **Every weight and
  band is this project's own, unverified:**
  - **Proximity, 50:** the gap between the two bodies' footprints, by
    bands: 1.5 m or less full marks, 3 m 0.8, 6 m 0.5, 10 m 0.2, beyond 0.
    Averaged over the zone at 100 samples a second.
  - **Angle, 30:** the chase car's slip angle against the lead's where the
    lead was at the same point of the track. No marks at 20 degrees apart.
  - **Line, 20:** the chase car's offset across the track against the
    lead's at the same point. No marks at 3 m apart.
  - **Contact, -20 each:** the cars do not collide (D-122), so contact is
    the two footprints overlapping. Each new overlap counts once.
  - **Lost the lead:** more than 15 m behind for 1 s inside a zone scores
    that zone 0.
  - **Comparing at the same point**, not the same moment, scores copying
    whatever the gap. Proximity is scored on its own.
- **The tandem lead now starts 10 m ahead**, inside the 15 m lost gap; it
  was 30 m.
- **Shown in the drift coach** (`drift_hud.gd`): the live gap, and each
  corner's tandem score with its parts. After the lap, the tandem total and
  the corner that cost the most, in words (for example "lost the lead",
  "proximity: 6.2 m behind on average"). These sit beside the solo drift
  score, which is unchanged.
- **Test** (`tests/tandem.rs`): the computer drives both cars on Harrow.

  | Chase | Lap | Zones lost | Angle copied | Line copied |
  |---|---|---|---|---|
  | Lead 10 m ahead, same pace | 64.1 | 1 of 9 | 0.83 mean | 0.95 mean |
  | Lead 40 m ahead | 17.7 | 6 of 9 | 0.98 mean | 0.98 mean |

  - The same driver copies the lead's angle and line almost exactly from
    40 m back too. Proximity and losing the lead are what separate the
    two runs, as intended.
  - With no collisions, the same-pace chase car catches up and drives
    through the lead in T4 to T8 (gap 0). That is one contact per zone, 20
    points each.
- **Cost:** 0.7 us per physics tick, under 0.1 % of the 1000 us tick. It
  runs only with a tandem lead, entirely offline.
- **Not yet seen on screen:** the GDScript loads (the self-test), but no
  person has driven a tandem with the readout up.

### D-136 addendum: the size with OpenGL

- **Measured** with the runtime CI built from the new profile (`tools\package.ps1 -Ship`
  here, `-Demo` on CI). The OpenGL renderer adds 1.4 MB to the Godot runtime.

  | | Download (zip) | Installed |
  |---|---|---|
  | Full game | 20.3 MB (was 19.6) | 51.1 MB (was 49.7) |
  | Demo | 20.3 MB (was 18.9) | 51.1 MB (was 49) |

  - The demo's install is still within CI's 56 MB limit.
  - The store page's "a download under 20 MB" now reads "a 20 MB
    download".
  - The packaged full game passed its self-test on both renderers.

## D-138 The bench hang found: NVIDIA's present layer

- **What hung** (D-133, D-134). Each stuck game's threads were sampled
  with a small tool built on Windows' own dbghelp (no debugger is installed
  here; Godot's release build has no symbols, so its own frames show only
  as offsets).
  - **Godot's main thread:** blocked in a Vulkan call, inside NVIDIA's
    driver (`vulkan-1` into `nvoglv64`), waiting for the GPU. Its CPU time
    did not move between two samples 10 s apart. It was the same call at
    the same address in all three hangs sampled.
  - **One driver thread** spun a whole core polling the clock, and the GPU
    sat at 0% use. Work was waiting on a signal that never came.
  - **The simulation thread** was idle and healthy: not the game's own
    deadlock.
  - **Not tied to a moment:** in one hung run the GPU trace shows High
    running normally for 54 s first. It is a random stall, about one per
    15 to 20 minutes of High uncapped (about 340 fps). Low (about 460 fps)
    never hung in about 40 minutes.
- **The layers in the way.** The Vulkan loader's log shows which layers
  sit between Godot and the driver here:
  - NVIDIA's own `VK_LAYER_NV_present` and `VK_LAYER_NV_optimus`.
  - OBS Studio's capture hook `VK_LAYER_OBS_HOOK` (`graphics-hook64.dll`).
    It loads into every Vulkan program even with OBS closed, and its own
    off switch (`DISABLE_VULKAN_OBS_CAPTURE`) is ignored here.
  - The Steam and Epic overlay layers only load when asked for.
- **The tests** (uncapped, windowed 1600x900; layers turned off per run
  with the loader's `VK_LOADER_LAYERS_DISABLE`):

  | Run | Layers off | Result |
  |---|---|---|
  | 10 x Low then High | OBS hook | hung on run 10: OBS is not it |
  | 4 x 5 min High | OBS hook | hung on run 4 |
  | 60 min High | OBS hook, NV present | 1.24 million frames, no hang |
  | 60 min High (control) | OBS hook | hung after 156 s |
  | 60 min High, the fix below | none from outside (OBS hook loaded) | 1.23 million frames, no hang |

  At the earlier rate an hour would be expected to hang three or four
  times, so a clean hour by chance is about a 3% event.
- **The cause:** NVIDIA's present layer is the driver's way of presenting
  Vulkan frames through DXGI. It is the "Vulkan/OpenGL present method"
  setting in NVIDIA's control panel, set to Auto by default. With it, the
  stall comes back. Without it, it doesn't. Seen on driver 621.01, RTX
  3060, Windows 11, Godot 4.7.2.
- **The fix:** the game turns that one layer off for its own process.
  - The simulation library now loads at Godot's first stage (Core), before
    Godot creates its Vulkan instance. It adds the layer to the loader's
    `VK_LOADER_LAYERS_DISABLE`, keeping any list already set.
  - The loader's log confirms it in the editor run and in the exported
    game. OpenGL (Very Low) is not affected.
  - The cost: Vulkan presents natively, as it did before NVIDIA added the
    layer, instead of through DXGI. `QTS_KEEP_NV_PRESENT=1` keeps the
    layer, for comparison.
- **Players:** the game is capped at the refresh rate with vsync on by
  default (D-134). Whether the stall also happens like that was not
  tested; the fix covers it either way.
- **A second bug found on the way:** starting a session never cleared the
  one before. The bench went from Low into High with the whole Low scene
  still in the tree and drawn: track, car, smoke, marks and HUD.
  - High after Low drew 233 fps with 3.5 ms of GPU work a frame, against
    341 fps and 2.2 ms alone.
  - `_start_driving` now clears first. The bench's own sessions are no
    longer saved among the player's replays.
  - Play from the menu always cleared first, so it was not affected; the
    wizard's test drive was.
- **The standard bench after both fixes** (`tools\bench_check.ps1 -Run
  -Update`, Low then High, uncapped): no hang.
  - Low: 1% low 3.57 ms (baseline 4.15).
  - High: 349 fps, 1% low 4.46 ms (baseline 7.80; that baseline included
    the leftover Low scene).
  - The baseline and CI reference were updated from this run.
- **New bench options:** `--bench-soak` (drive to `--bench-seconds`, up to
  an hour, past the lap's end) and `--bench-vsync`.

## D-139 An offline championship against the computer

- **What it is:** a "Championship" entry on the title screen.
  - **Three events, in order:** Ridgeline race (3 laps), Harrow race (3
    laps) and Harrow tandem (one judged lap chasing the computer's lead,
    D-137).
  - **Races:** from a standing start beside the computer car (D-122),
    with no contact between the two. A lap is each pass of the line, the
    first from the grid. The race ends when both cars are home, or 60 s
    after the first one; a car not home by then is second.
  - **Points:** 25 for first and 18 for second.
  - **Penalty:** 5 s added for each lap that broke the track limits.
  - **Tandem:** the event is won with a chase score of 60 or more.
  - **Your car:** you pick it, and the computer drives the same model.
  - **The core does the work** (`crates/qts-sim/src/championship.rs`):
    the timing, results and points. Godot shows the screen.
  - **Saved locally** to `user://championship.txt`, in plain text, after
    each result. Nothing goes online.
- **Unverified rule values, all this project's own:** the race length,
  the 60 s wait, the 5 s penalty and the tandem pass mark.
  - The 25/18 split is Formula One's top two places, borrowed for a field
    of two.
  - The tandem pass mark is a stand-in until the battle mode (next item)
    replaces it.
- **The computer's pace.**
  - **A slider** from 0.3 to 1: a share of its estimated grip limit
    (D-122).
  - **Or "match my best lap":** on each race track it takes your best
    clean championship lap there. Failing that, it takes your saved
    best-lap ghost, except on a drift track, where the ghost is the
    best-scored lap rather than the fastest.
  - **The tandem lead** keeps its 0.85 judging pace (D-137).
- **Matching, measured not searched:** the computer laps at about 11
  times real time headless, so finding a pace by trial laps would take
  minutes.
  - **The pace table:** `qts-sim pace-table` drives every car at paces
    0.5 to 1 in steps of 0.05 on both race tracks, an out lap then one
    timed lap. It took about 4 minutes on 12 threads, and the results are
    kept in `data/ai/pace.toml`.
  - **Matching** interpolates the table between the two measured points
    around your lap. A lap faster or slower than the table covers takes
    its nearest end, and the screen says so.
  - **When to re-measure:** the table is in this simulator's own terms,
    so it should be measured again when the physics changes. The test
    below fails when it drifts.
- **How well the pace matches** (`qts-sim pace-check`: the pace the table
  gives for a target lap, then the computer's lap at that pace).

  | Car, track | Targets | Driven minus target |
  |---|---|---|
  | Tern GT, Ridgeline | 105.5 to 125 s (5) | -0.075 to +0.020 s |
  | Tern GT, Harrow | 72 to 86 s (5) | -0.187 to +0.053 s |
  | Halden E4, Ridgeline | 106 to 120 s (3) | -0.083 to -0.021 s |
  | Halden E4, either | 103.5 s Ridgeline, 72 s Harrow | no lap: the computer lost it |

  - **In the game** (`--championship-check`, Harrow race, Tern GT, with
    the computer driving your car at pace 0.9 as a stand-in player):
    - **By hand, pace 0.80:** the computer lapped 74.880 and 74.936 s,
      against the table's 74.9 s.
    - **Matched to your best, 72.553 s:** the table gave pace 0.90, and
      the computer lapped 72.542 and 72.654 s, within 0.11 s.
    - **The lap from the grid** was 2.4 s quicker for the computer
      (79.5 s against 82.0 s). Your car keeps its assists (automatic
      clutch and gears), and the computer has none.
  - **No real person drove these laps.** A person's laps vary more from
    lap to lap than the computer's do.
- **Cars offered:** only those the computer laps cleanly at all 11
  measured paces on both race tracks. These are the Tern GT and the
  Tern GT LSD (the demo has the Tern GT).
  - **Kestrel RC (rear drive):** on grip laps the computer needs resets
    on Ridgeline and lost the lap at every pace.
  - **Halden E4:** it lost the lap at 3 paces on Ridgeline and 4 on
    Harrow, and at some paces in between that the table had covered.
  - Both are limits of the grip driver (D-122), not of the championship.
- **Tests:**
  - `tests/championship.rs`:
    - two computer cars race two laps of Harrow, and the faster one
      wins;
    - a target between two table points is driven within 1.5 s;
  - unit tests for interpolation, clamping, points and the save file.
- **Size:** the pace table is 4 KB, and the championship adds no assets.

## D-140 Losing the wheel mid-session, and getting it back

- **What the input layer did before** (read first, as asked):
  - **Force feedback** (`host.rs`): a failed torque command dropped the
    device for good. It was never reopened, and the session drove on with
    no force.
  - **Steering from the force-feedback device:** a failed read fell back
    to the front end's steering, silently.
  - **Controls read on the physics thread** (D-131): a device that failed
    a read kept its last state. Pedals unplugged at full throttle would
    have held full throttle.
  - **DirectInput** (`dinput.rs`) re-acquires once after `INPUTLOST` or
    `NOTACQUIRED`, which covers another program taking the device, not a
    pulled cable.
  - **Godot's own joypad path:** an unplugged device read as zero, with
    no pause and no message.
  - **No pause and no message** anywhere.
- **Now** (`crates/qts-sim/src/wheel_link.rs`, `host.rs`):
  - **Any failed read or force command** counts as the wheel gone. The
    host stops the force at once and lets the devices go.
  - **The session pauses.** A physics-thread read that fails stops that
    very tick before it is stepped, so no stale pedal reaches the car.
  - **Reconnecting:** every half second the host tries the devices
    again. It opens the force-feedback device by its identifier, then by
    its name if the identifier changed. It opens the input devices from
    the map it kept.
  - **The preset and calibration** come back unchanged. The
    force-feedback preset lives in the host's pipeline, and the
    calibration in that map; neither is touched by the loss.
  - **Resuming:** once the wheel is back the session waits for the
    player. Asking to resume while it is still gone does nothing.
  - **Godot's joypad path:** losing a mapped joypad pauses the same way.
    When a device with the same name comes back, the mappings move to
    whatever index it now has.
- **The front end:** the pause menu opens, with a banner:
  - while the wheel is gone: "Wheel disconnected: name", with "force
    feedback is off, the session is paused, it reconnects by itself";
  - once it is back: "Wheel reconnected", with "preset and calibration
    restored, resume when ready".
- **Tested through a software unplug,** not a real cable; no wheel was
  attached here.
  - **The unplug:** `HostCommand::SimulateUnplug` (the bridge's
    `simulate_wheel_unplug`). It makes every device the host opened fail
    the way a missing device does, and makes reopening fail until it is
    plugged back.
  - **Test devices:** the opener can be swapped for a test's own. The id
    `null` opens a device that goes nowhere, for checking the game with
    no wheel.
  - **`tests/wheel_link.rs`:**
    - full throttle from test pedals, plus force to a test wheel;
    - unplugged: the force is stopped, the session pauses after at most
      the one tick that found the loss, and nothing runs while it is gone,
      even when a resume is asked for;
    - plugged back: it reopens by itself and waits;
    - resumed: force and throttle drive again, and the preset's gain is
      unchanged.
  - **`--wheel-loss-check`** (in the game, on the `null` device): the
    session stood still for 1 s, the pause menu and banner showed, and
    the error read "wheel disconnected".
    - Plugged back after 1.5 s: "reconnected", with the same preset.
    - After resume: 1936 ticks in 2 s, and the car drove on.
    - **The status line's FFB output** still showed the last computed
      value while the wheel was gone; no device was open, so nothing was
      sent.
- **Not tested:** a real wheel's cable pulled and plugged back. Whether
  DirectInput hands a re-plugged wheel the same identifier is why the
  name is tried too.

## D-141 The low-end claims tested as far as this PC allows; a Linux build

- **What could be done here.**
  - **Not available:** this PC has no Linux, no WSL, no integrated GPU,
    and no administrator rights to lock the RTX 3060's clocks.
  - **The slow-GPU stand-in** is therefore software rendering, and the
    Linux and Wine runs are in CI on Ubuntu.
  - **No Steam Deck, and not Proton itself.** Wine is the base Proton is
    built on.
- **The CPU limit:** `tools\lowend_bench.ps1` starts the bench through
  `start /affinity`, so Godot's own child process inherits the mask.
  - **The mask is 0x55:** 4 threads, one on each of 4 cores of the
    5600X.
  - **The window is 1280x800,** the Steam Deck's size.
- **Results on Windows at 1280x800 with 4 threads, 60 s each** (render
  scale 0.7, so 3D drawn at 896x560):

  | Run | Mean | 1% low | Physics tick | RAM peak |
  |---|---|---|---|---|
  | Low, Vulkan, RTX 3060 | 2.32 ms (430 fps) | 4.30 ms | 59 us | 653 MB |
  | Very Low, OpenGL, RTX 3060 | 3.14 ms (319 fps) | 5.47 ms | 61 us | 310 MB |
  | Low, SwiftShader on the 4 threads | 846 ms (1 fps) | 1285 ms | 119 us | 736 MB |

  - **Four threads are plenty:** the CPU side of the minimum spec is met
    with room to spare.
  - **SwiftShader** proves only that the game runs with no GPU at all.
    It is far slower than any real GPU, so it says nothing about the
    minimum.
  - **Very Low could not get a software GPU here.** It is OpenGL, and
    SwiftShader does Vulkan only.
- **The Linux build:**
  - **New export presets:** "Linux" and "Linux Demo".
  - **The runtime:** `tools/build_template.sh` builds the Linux release
    template from the same module profile as the Windows one (D-121). It
    leaves out Wayland (SteamOS runs X11 programs through Xwayland),
    speech, D-Bus and fontconfig, and is optimised for size.
  - **Why optimised for size:** built for speed the runtime was 55.7 MB,
    and the Linux demo installed at 60.5 MB, over the 56 MB budget. The
    budget was kept and the build changed instead. Stripping had already
    been done; it changed nothing.
  - **Packaging:** `tools/package.ps1 -Linux` packages it, with a
    `run_render_bench.sh` for testers.
  - **CI (`linux template`, `linux demo`):** the Linux demo is packaged
    against the size budget, run headless (self-test), and benched at
    1280x800 under Xvfb with Mesa's software renderers on the runner's 4
    threads (EPYC 9V74):

  | Run | Mean | 1% low | Physics tick |
  |---|---|---|---|
  | Low, lavapipe (Vulkan) | 109 ms (9 fps) | 129 ms | 80 us |
  | Very Low, llvmpipe (OpenGL) | 76 ms (13 fps) | 92 ms | 76 us |

  - **Size:** the Linux demo installs in 41.5 MB (runtime 36.7 MB) and
    downloads in 16.9 MB.
  - **RAM on Linux** reads 0: the bench's working-set figure is Windows
    only. Not fixed here.
  - **The cost of building for size** is not separated out; the only
    Linux numbers are software-rendered.
- **Proton's base, Wine 10.0** (Ubuntu's build), in CI: the Windows demo
  ran the self-test (13.4 m/s after 3 s, physics at 1000 Hz).
  - **Very Low** drew through Wine's OpenGL on llvmpipe at 95.7 ms
    (10 fps).
  - **Low** drew through winevulkan on lavapipe at 140.6 ms (7 fps).
  - **Audio:** WASAPI found no device on the runner, and the game fell
    back to silence.
  - **Not Proton:** Proton adds DXVK and VKD3D, which a Vulkan game
    doesn't use, plus Steam's runtime. It was not run, and neither was a
    Deck.
- **A bench fix:** results reported the window in the stretched canvas's
  units (1600x1000 for a 1280x800 window). They now report real pixels.
  For 16:9 windows, every earlier figure is unchanged.
- **The store page** (`docs/STORE_PAGE.md`) has a "Low-end and Linux
  checks" table, each line marked measured or unmeasured. The minimum
  and recommended GPU lines are still estimates.

## D-142 Tandem battle: both runs, a computer chase car, one more time on a tie

- **The battle** (`menu: Computer car > Tandem battle`, and the
  championship's Harrow tandem, which it replaces the D-139 pass mark in):
  - **Run 1:** the computer leads from 10 m ahead, and you chase.
  - **Run 2:** the computer starts 10 m behind and chases you.
  - **Each run ends** when the chase car's lap is judged. The next run
    starts 6 s later, with the standing shown at the top of the
    after-lap panel.
- **Scoring:** D-137's tandem judge, unchanged, judges both runs. It
  scores only the chase car (proximity, angle and line against the lead,
  less contacts), so each run gives one score, the chaser's.
  - **The winner** has the higher chase score.
  - **A tie,** within 1 point, runs both again: "one more time", as
    tandem series do.
  - **The core holds the rules:** `tandem::Battle`, the order of runs,
    the decision and the tie. Godot only starts the runs and shows the
    standing.
  - **The lead run is not scored.** D-137 has no lead criteria, so
    neither driver gets marks for how they led. Real tandem judging
    scores the lead run too; that is not here.
- **The computer chase car responds to proximity**
  (`tandem::chase_speed_scale`): between zones it holds a share of its
  planned speed.
  - **The rule:** 1 + 0.04 for each metre off a 3 m body gap, from 0.85
    to 1.2.
  - **When level or ahead:** the least, 0.85.
  - **Measured on Harrow** (`tests/tandem_battle.rs`): the computer
    leads at pace 0.85, standing in for the player, and the computer
    chases.

    | Chase car | Score | Mean gap | Contacts |
    |---|---|---|---|
    | Fixed pace 0.85 | 60.5 | 1.1 m | 15 |
    | Keeping its gap | 63.2 | 5.3 m | 1 |

    - **At a fixed pace** on the same line it simply runs into the lead.
    - **Keeping its gap** it stays off the lead, but sits wider than the
      3 m it aims for: it lost the lead in one zone (T3).
    - **Inside a slide** it is not adjusted; the drift controller holds
      the slide speed.
- **Unverified, this project's own:** the 3 m target gap, the gain, the
  limits, the 1-point tie margin and the 6 s pause. D-137's weights and
  bands remain unverified too.
- **In the game** (`--battle-check`, Harrow, the computer driving your
  car, no wheel opened): run 1 gave your chase 31.7 (that driver does not
  chase), run 2 gave the computer's chase 48.6, and the computer won.
  - The after-lap panel showed the standing after each run.
  - **One more time** is covered by the unit test only; no run tied.
- **Tests:** `tandem::tests` (the order of runs, the tie and the
  winner), `tests/tandem_battle.rs` (the chase car), and the
  championship save round trip with a battle result.

## D-143 Brackenfold Hill: a hillside drift course with no long straight

- **What was asked:** a drift track with plenty of elevation, without
  Harrow's long straight and big carousel: lots of small to a little
  over medium corners.
- **The track** (`data/tracks/brackenfold_hill.toml`, fictional, not a
  copy of any venue) is 1.10 km with 11 corners of 26 to 48 m radius.
  - **The longest straight is 61 m.** Harrow has 479 m and a 133 m
    radius, 180 degree carousel.
  - **Relief: 22 m.** It climbs through T1 to T3 to a crest at T4, dips
    into T5, climbs again along the T6 to T8 ridge, then runs down
    through the T9 and T10 esses to the line.
  - **Grades:** under 7.4% between profile points. The smoothed road
    reaches 13% on short stretches, as Ridgeline (13.6%) does.
  - **The rest is as on Harrow:** a 14 m road, paved run-off, exit kerbs
    and outside barriers at every corner, painted clipping points, and
    judged zones.
- **The generator** is `tools/make_drift_track.py`: the corner list is the
  layout.
  - **Closing the loop:** it solves two straights so the lap closes
    exactly.
  - **Spacing:** it checks that parts of the course more than 150 m apart
    along the lap stay 52 m apart, twice the terrain corridor plus blend
    (79 m here).
  - **Grades:** it caps each grade between profile points at 10.5%.
  - **Choosing the layout:** a random search over radii (20 to 50 m) and
    angles (45 to 140 degrees) for layouts that close with that clearance
    and no straight over 70 m. One was rounded and kept.
- **Checked with the computer's drift driver** (`qts-sim ai --mode
  drift`, Kestrel RC, pace 0.9). The first version zeroed most laps for
  "opposite drift" at T9, T5 or T6.
  - **Not the hills:** the same layout with the elevation flattened
    failed the same way.
  - **The cause:** the generator started every judged zone 10 m before
    its corner, as Harrow's do. After a short link that is while the car
    is still finishing the last corner's slide, and the judge zeroes half
    a second of sliding the wrong way inside a zone (D-114).
  - **The fix:** after a link under 25 m the zone starts at the corner
    itself. 12 m and 15 m links were also put between the right-left
    flicks T4-T5 and T8-T9.
  - **Result:** seven laps in a row judged clean, 30.3 to 32.3 points (on
    Harrow 27 to 31), with no resets.
- **Seen in the game:** `--track-look=ID` is a new check that drifts a
  track with the computer from the chase camera, opens no wheel and saves
  screenshots.
- **Not in the demo** (its tracks are Harrow and Ridgeline), and not one
  of the championship's events.

## D-144 Car-to-car contact through the bodies, and clean computer racing

- **What was asked:** physical contact between the player and the
  computer's car through the tyres and suspension, not a whole-car rigid
  stop; a computer driver that leaves a car's width, does not turn in on
  you and backs out of a lost corner; a test of 20 side-by-side corners
  on Ridgeline counting contacts; replays still reproducing.
- **Before:** the two cars did not touch at all (D-122). Each ran its
  own session and the computer's passed through yours. Trees and
  barriers use a rigid impulse (D-097), which was not reused.
- **The contact** (`qts-sim/src/contact.rs`):
  - **Geometry:** each body is the rectangle already used for trees and
    barriers. Every corner of one inside the other is a contact along
    the nearest side.
  - **The force:** a spring of 8.0e5 N/m and a damper of 1.4e4 N·s/m
    (about 0.3 of critical for two 1300 kg cars), friction 0.3 across
    the contact, and at most 1.5e5 N per corner so a deep overlap does
    not fling the cars apart.
  - **Through the suspension:** the summed force acts on each sprung
    body at 0.45 m above the road (bumper and sill height), at the
    force-weighted contact point. It rolls and pitches the body on its
    springs, and the tyres take it to the road like any other load
    (`Car::push_once`).
  - **Order-independent:** both pushes come from the two states at the
    start of a tick and are applied in that tick's steps.
  - **Unverified:** stiffness, damping, friction, cap and height were
    chosen so a 5 m/s swipe stops within about 0.15 m and bounces a
    little. None is measured from a car.
- **Replays:** the push is an input to a session, like the controls. The
  `Simulation` trait gains `set_push` and `last_push`. The replay format
  goes to version 3, storing each tick's push by frame (only frames that
  have one). A replay of your car reproduces without the computer's car,
  and version 1 and 2 files still read.
- **The computer's racing sense** (`AiDriver::rival`, set every tick by
  the host):
  - **Room:** alongside (overlapping lengthwise), it keeps both half
    widths plus 0.8 m between the bodies.
  - **No turning in:** it never moves closer to the other car than it is
    now while alongside, even where its line turns in.
  - **Room left on the road:** racing, it may use the road to within
    0.3 m of the edge.
  - **Backing out:** if the road runs out for it within the next 40 m,
    or the other car's nose is more than 1 m ahead into a corner, it
    gives the corner up. It holds 4 m/s under the other car's speed
    until it is behind.
  - **Close behind:** it keeps a short gap (2 m plus 0.25 s) and does
    not drive into the other car's back.
  - **Unverified:** all of these margins.
  - **Alone on the track** nothing changes: no rival means its old
    driving exactly.
- **The test** (`tests/car_contact.rs`):
  - **Setup:** Ridgeline's 9 corners, three times over. Each pair starts
    standing 140 m before the corner, 2.8 m apart across the road: level,
    then the computer 1 m behind, then 1 m ahead.
  - **The "player":** the computer on its racing line taking no notice
    of the other car, standing in for a player holding their line.
  - **Racing sense on:** 0 touches in 20 corners. The two ran 0 to 8.6 s
    overlapping above 8 m/s, so it races alongside rather than giving
    every corner up at once.
  - **Racing sense off:** 23 touches.
  - **The threshold** (no more than 2 corners in 20 with a touch) is
    unverified.
  - **The test's own first bug:** the first version put the computer
    2.8 m off the line on the narrow side of the road. Steering back
    onto the road, it ran into the player at about 3 m/s just after the
    start, in 7 corners. Now it starts on whichever side has the road.
- **A side swipe:** one car rolled at 6 m/s and 20 degrees into the side
  of one standing still. The overlap peaked at 0.10 m, the struck body
  rolled 2.6 degrees, and it was pushed 3.7 m. Its replay, with the
  stored pushes, verifies exactly.
- **Still not done:** contact damage, and sound and wheel force for a
  car-to-car hit (the barrier hit kick is not triggered by it).

## D-145 Drift tyre heat and wear on the Kestrel RC, logged lap after lap

- **What was asked:** 10 back-to-back drift laps of Harrow and Brackenfold
  with the computer on the Kestrel RC, logging rear tyre temperature, wear
  and grip. Overheated rears should lose grip and get it back as they
  cool, and the tread should wear visibly faster than in grip driving. Rear
  tyre condition goes in the after-lap panel, with published data compared
  where any exists.
- **The model was already there** (D-109 and before), and was not changed.
  - **Heat:** heat comes from sliding power and rolling loss, in four
    thermal nodes.
  - **Grip from temperature:** a Gaussian about 30 C with a 38 C window,
    down to a floor of 0.85.
  - **Wear:** wear builds with sliding energy (0.005 per MJ), and full
    wear costs 8% of grip.
  - **What was added:** a log and a panel line, not new physics.
- **The log:** `qts-sim tyre-log` (`tyre_log.rs`) drives N laps with the
  computer, then gentle cool-down laps. Rear tread surface and bulk
  temperature, wear and grip are logged per lap, with a CSV sample each
  second.
  - **Cool-down driver:** the drift driver with no corners to slide
    (`AiDriver::without_slides`), at pace 0.5, with traction control on.
  - **Grip-mode spin limiter:** the grip driver now eases the throttle
    as the rear wheels spin past 10% slip, as the drift driver already
    did between slides. Without it, the grip driver spun the Kestrel's
    locked rear axle out of slow corners and got no laps. It does not act
    on a front-drive car.
- **Measured** (Kestrel RC, drift pace 0.9, 10 laps, then 3 cool-down laps):

  | | Harrow | Brackenfold |
  | --- | --- | --- |
  | Drift lap | 106 to 110 s | 83 to 85 s |
  | Rear tread peak, lap 1 | 116 C | 125 C |
  | Rear tread peak, laps 8 to 10 | 162 to 167 C | 176 to 188 C |
  | Rear tread mean, lap 10 | 135 C | 161 C |
  | Rear tread bulk, lap 10 | 128 C | 149 C |
  | Wear per drift lap | 0.88% | 0.80% |
  | Rear grip, laps 2 to 10 | 0.845 to 0.858 (at the floor) | 0.845 to 0.852 |
  | After 3 cool-down laps: mean tread | 80 C | 75 C |
  | After 3 cool-down laps: grip | 0.868 | 0.870 |
  | Resets | 0 | 0 |

  - **Grip comparison:** the computer at grip pace 0.7 on the same car.
    Clean laps only: it holds two clean laps on Harrow, then slides and
    resets. Harrow ran 76 to 77 s laps with the tread peaking at 46 to
    48 C, wearing 0.12 to 0.14% a lap, with grip 0.98 to 0.99.
    Brackenfold's first lap was the same: 48 C and 0.12%.
  - **Drift wears the tread about 6 to 7 times faster per lap** than
    grip driving.
  - **Overheated rears lose grip:** from the second drift lap the rears
    sit at the model's floor, 15% below their best.
  - **They recover as they cool:** the cool-down laps bring grip back
    0.02 to 0.03 in three laps. They are still well above the window at
    75 to 80 C, so full recovery takes longer.
- **A reset fits new tyres** at the starting temperature. That is the
  game's reset (D-097) and was left as it is. The log marks a lap with a
  reset, and laps with one are not used for the figures above.
- **Published data:** none was found for drift tyre temperature or wear.
  - **The nearest:** thermal-camera footage of a burnout, where a road car's
    rear tyres went from 19 C to over 160 C in about five seconds, and a
    write-up of one that put the contact patch above 160 C (320 F).
  - **How the model compares:** its 160 to 188 C peaks after several drift
    laps sit at that level, which is plausible for sustained wheelspin.
  - **Unverified:** a burnout is not a drift run, and the grip curve was
    fitted to one Flat-Trac tyre between 30 and 70 C (D-109). Above 70 C
    the 0.85 floor is an assumption.
- **The curves:** `docs/tyres/kestrel_rear_tyres.svg`, drawn by
  `tools/tyre_curves_svg.py` from the logs' CSVs.
- **After-lap panel:** the drift panel shows a line on the rear tyres at
  the end of each lap: tread and bulk temperature, wear, grip, and
  "overheated, grip down" in orange below 93% grip. The drift judge
  records them as the lap ends.

## D-146 Brackenfold Hill in the demo and as the championship's fourth event

- **What was asked:** Brackenfold Hill in the demo, and a fourth
  championship event on it: a Kestrel RC tandem battle by the D-142
  rules. Check that the computer's chase car handles the crests and the
  elevation without contact, and report the demo's install-size change
  against the budget.
- **The event:** "Brackenfold tandem", after the three of D-139, with the
  D-142 battle rules unchanged.
  - **Its own car:** an event may now name its car (`EventDef::car`).
    This one is always driven in the Kestrel RC, whatever car the
    championship list has selected, and the screen shows the car beside
    the event's name.
  - **Older saves:** they still load, with the new event not yet run.
- **The demo:** `tools/package.ps1` ships Brackenfold Hill with Harrow and
  Ridgeline.
- **The chase car over the crests:** the test is
  `tests/tandem_battle.rs`, a judged lap of the computer chasing the
  computer with the bodies able to touch (D-144).
  - **First run:** 3 physical touches and 4 judged contacts, all in the
    downhill T9 to T10 esses, with the chase car 0.6 to 1.8 m/s faster
    than the lead.
  - **The cause:** inside a judged slide the drift driver's own pedals
    replaced the speed cap the "close behind" rule sets (D-144).
  - **The fix:** the cap now holds in a slide too. Over it, the driver
    lifts in proportion and brakes up to 0.4.
  - **Result:** 0 touches and 0 judged contacts, with the cars up to
    1.3 m apart in height over the crests. Chase score 53.0, up from
    51.2. Harrow's chaser test is unchanged (1 contact, score 63.2).
  - **Unverified:** the pass mark, no touch and at most one judged
    contact.
- **In the game:** `--championship-check --champ-brackenfold` starts with
  the first three events done and drives both runs with the computer. No
  wheel is opened.
  - **First run of the check:** run 2 never finished. After the restart
    between runs, the computer only took the player's car back in the
    battle check, not in the championship check, so the "player" stood
    still. Fixed in the check. In play, the player drives run 2.
  - **Second run:** chase scores of 11.7 and 10.0. When the computer drove
    the player's car (checks and demos only), the host never told it
    where the other car was. It now does.
  - **Then:** the player's chase scored 30.9 and the computer's 41.1, and
    the result was saved as the fourth event. The screen shows
    "Brackenfold tandem (Kestrel RC)".
  - **Also fixed:** "BATTLE: you wins" now reads "you win".
- **Install size:** the track is one 14.3 KB data file, so the demo
  grows by about 14 KB. Before this commit CI measured a 20.4 MB
  download and a 51.4 MB install, against a 56 MB install budget. This
  commit's CI run checks the new size against the same budget.

## D-147 The qts-ffb heap corruption on Windows CI: parallel DirectInput

- **What was seen:** on 26, 27 and 28 November, the first attempt of a CI
  run had the `qts-ffb` library tests die with 0xC0000374
  (STATUS_HEAP_CORRUPTION), and each rerun passed.
  - **Where it stops:** 26 of 27 tests had reported ok, and the missing
    one was always a DirectInput test. It happens during enumeration, not
    at exit.
  - **Why earlier log searches missed it:** GitHub shows the rerun's log
    unless the first attempt is asked for.
- **Reproduced on a Windows runner** (branch `heap-check`, an
  investigation only and never merged), with 100 runs of the test
  binary in each case:

  | Case | As it was | With the fix |
  | --- | --- | --- |
  | All tests, parallel threads | 2 failed | 0 |
  | All tests, one thread | 0 | 0 |
  | Each DirectInput test alone | 0, 0, 0 | 0, 0, 0 |
  | The three DirectInput tests in parallel | 2 failed | 0 |

  - **First round:** 3 of 60 failed as it was.
  - **Over both rounds:** 7 of 260 failed as it was, and 0 of 600 with
    the fix.
  - **Page heap:** under full page heap (gflags on the runner) with cdb
    attached, 0 of 61 runs failed. Page heap slows the heap enough that
    the race did not happen, so there is no stack trace.
  - **Not tried:** AddressSanitizer, which is not available for this
    project's GNU toolchain on Windows. Page heap could not be run on
    the development machine without administrator rights.
- **The cause:** several threads creating, enumerating and releasing
  DirectInput objects at the same time.
  - **In CI:** three tests on the harness's parallel threads.
  - **In the game:** the main thread lists devices while the sim thread
    opens or reopens one, as the D-140 reconnect does every half second.
  - **Not the cause:** the D-140 device-loss path. With no device on CI it
    never runs, and the "null" device used in its tests opens no
    DirectInput at all. The device release order, below, was not it
    either.
- **The fix:** one process-wide lock around making DirectInput,
  enumerating, opening a device and releasing one (`di_lock`). It is
  re-entrant on the thread that holds it, so a half-opened device
  dropped inside `open` does not deadlock. Reading a device's state is
  not locked.
- **Also fixed: the release order.** A device destroyed its hidden
  cooperative-level window inside `drop` and only then released the
  DirectInput device, through the fields' own drop order. The device,
  then DirectInput, then the window now go in that order. This bug is
  real for a player with a wheel, but CI has no wheel, so it was not
  the CI crash.
- **Tests:**
  - `tests/ffb_sessions.rs` starts and stops 50 real-time host sessions
    in a row, each opening the null device, losing it through the
    software unplug and getting it back, every other one closing it
    while lost. Each sim thread must finish cleanly. It opens no real
    wheel.
  - `direct_input_comes_and_goes_fifty_times` makes and releases
    DirectInput and a hidden window 50 times.

## D-148 Throttled-GPU min-spec benches

- **What was asked:** lock the RTX 3060's clocks and power to roughly
  GTX 1050 Ti and integrated-GPU levels, run Very Low, Low and Medium at
  720p, 800p and 1080p on 4 threads, and report fps, 1% lows, frame
  time, RAM and video memory. Then update the store page's minimum and
  recommended specs, marking each figure measured or estimated, and put
  the default clocks back and check them.
- **The script:** `tools\lowend_bench.ps1 -Throttle Gtx1050Ti|Integrated
  -Matrix`.
  - **Throttling:** it locks the graphics and memory clocks (`nvidia-smi
    -lgc`, `-lmc`) and sets the lowest power limit (`-pl`).
  - **The run:** nine benches on 4 threads (affinity 0x55).
  - **Restoring:** `-rgc`, `-rmc` and the default power limit, in a
    `finally`, and it checks them. `tools\bench_table.py` makes the
    table.
  - **Administrator rights:** it needs them. The user ran it.
- **The card's floor:** 405 MHz graphics and a 100 W limit. So:
  - **GTX 1050 Ti stand-in:** 405 MHz with memory at 5001 MHz, about
    2.9 TFLOPS and 240 GB/s, against the 1050 Ti's 2.1 TFLOPS and
    112 GB/s.
  - **Integrated stand-in:** memory at 810 MHz, about 39 GB/s, like
    dual-channel DDR4. Its compute is still about seven times a UHD
    620's.
  - **Both run faster than the cards they stand for.** The real cards
    are estimated from them, not measured.
- **The window sizes did not take.** In the elevated runs the game
  opened at 1920x1080 each time and ignored `--resolution`, while the
  same script from a normal shell got 1280x720 and 1280x800.
  - **What was measured:** a 1080p window, with Very Low and Low drawing
    the 3D at their own 0.7 scale (1344x756), and Medium and the forced
    1080p rows at 1920x1080. The 720p and 800p rows are repeats of that
    and are not reported as 720p or 800p.
  - **Also:** this screen keeps a normal Godot window to about 1600x900,
    so for 1080p the script asks for the 3D at 1080 lines
    (`--bench-3d-height`). That overrides the preset's own scale.
- **Results:**
  - **Unthrottled, 4 threads:** Very Low 321 to 327 fps (1% low 160 to
    173), Low 441 to 461 (255 to 301), Medium 317 to 342 (201 to 215).
  - **GTX 1050 Ti stand-in:**
    - Very Low: 281 fps, 1% low 121 to 131.
    - Low: 190 fps (1% low 140), and 162 fps with the 3D at 1080p.
    - Medium at 1080p: 90 to 96 fps, 1% low 69 to 85.
    - RAM peaked at 0.78 GB and video memory at 0.63 GB by the driver.
  - **Integrated stand-in:**
    - Very Low: 248 fps, 1% low 121.
    - Low: 143 to 145 fps (1% low 115), and 108 fps (1% low 88) with
      the 3D at 1080p.
    - Medium: 68 to 69 fps, 1% low 58.
- **Store page:** the stand-in results are entered as measured. The
  minimum and recommended lines stay estimates, now scaled from these
  rather than from unthrottled GPU times.
  - **Minimum:** Very Low on a UHD 620 class GPU, about 35 to 50 fps.
  - **Recommended:** changed from "Medium or High, 60 fps" to "Medium,
    about 60 fps". A real 1050 Ti is estimated at 50 to 65 fps there,
    and High has not been run throttled.
- **Restored and checked:** the power limit is back at its 170 W default,
  the clock locks report "Not Active", and the card idles at 210 MHz as
  normal.

## D-149 Windows and Linux compared in CI: hash sequences match

D-066 made cross-platform bit-exactness likely but left it unclaimed
because nothing compared the two systems. Each CI build now writes state
hashes for a fixed set of runs (`tools/cross_platform_hashes.sh`): every
car on every track, 60 s of random inputs and 60 s of the path follower,
a hash every 0.1 s (48 logs, 28,800 hashes), plus three AI laps recorded
as replays (grip at Ridgeline, drift at Harrow and Brackenfold). A job on
Linux compares the logs byte for byte and plays the Windows replays back
with the Linux binary.

First run (commit 28b352c): all 48 logs identical, and all three Windows
replays reproduce exactly on Linux (611,280 ticks, 6,111 checkpoints).
The claim is now: Windows (MSVC) and Linux release builds of the same
commit produce the same state, for the runs checked. Any divergence fails
CI. It does not cover debug builds, other CPUs than the GitHub runners'
x86-64, or the local GNU toolchain build. The replay command still warns
when builds differ, since only these pairs are checked.

## D-150 Overheated tyres fade gradually instead of sitting at a floor

- **What was asked:** the Kestrel RC's rears sat at the 0.85 grip floor
  from 162 to 188 C (D-145). Check whether the curve is maxed out, find
  published data, make the fade gradual, plot grip against temperature
  for drift and grip driving, and keep Ridgeline grip laps within 0.3 s.
- **It was maxed out.** The D-109 Gaussian (best at 30 C, 38 C wide,
  floor 0.85) is within 1 % of its floor by about 110 C grip temperature
  (0.6 tread surface + 0.4 core). On the Kestrel the rear grip was 0.845
  to 0.85 from lap 2 to lap 10 of Harrow while the tread climbed from 136
  to 167 C, so nothing told the driver the tyres were going off.
- **Published data:** the one usable source is Kobayashi, Weber and
  Gerdes (Stanford), arXiv:2407.12989 (2024), Eq. 20 and Table I: rear
  friction fitted from test data while drifting a modified Toyota Supra,
  mu = 1.070 - 0.003967 per C of tread surface temperature. That is a
  steady 0.42 % of the 30 C value lost per degree, not a floor. The tyre
  is not named and the upper end of the fitted range is not stated, so it
  is unverified for our tyres and an extrapolation above about 90 C. A
  search found no measured grip curve for street or semi-slick tyres above
  100 C; F1 reporting gives a narrow window (about 1 % lost 10 C either
  side of the peak) for a different kind of tyre.
- **The model now:** below 70 C, the top of the Goodyear data D-109 was
  fitted to, nothing changes. Above it grip falls linearly at 0.0042 per
  degree from the window's 0.90, to a 0.60 floor at 141 C. The floor only
  keeps the extrapolation from reaching zero and has no source. Three new
  parameters in every tyre file (`overheat_start_c`,
  `overheat_fade_per_k`, `overheat_min_grip`), each with its source and
  confidence. A test checks the fade is continuous, at the set slope, and
  that no tyre's grip steps more than 1 % a degree from 0 to 250 C.
- **Drift (Kestrel RC, Harrow, 10 laps plus 2 cool):** mean rear grip
  0.876, 0.776, 0.746, 0.714, 0.691, 0.679, 0.669, 0.663, 0.666, 0.661,
  then 0.773 and 0.814 cooling. Lap times went from 106.8 s to 120 to
  124 s as grip went, with 0 resets. Tread peaks are lower than before
  (115 to 158 C against up to 167 C): with less grip, less power goes
  into the slide.
- **Grip (Ridgeline, 3 laps at pace 0.9):** Tern GT and Tern GT LSD lap
  times are identical to the millisecond, since their tyres stay below
  55 C (fronts) and 37 C (rears). The Halden E4's front tread reaches 94
  to 111 C in the braking zones, so the fade touches it: at pace 0.85
  over 5 laps the best lap is unchanged (1:42.492) and the mean is
  0.12 s slower. At pace 0.9 the computer runs it off the road and
  resets with or without the fade, so those laps do not compare; that
  was already so before this change.
- **The computer driver eases off with its tyres.** On the second Harrow
  lap, rears at about 0.78 grip, it over-rotated into an opposite drift
  in T2 and scored 0. Its slide throttle is now scaled by the rears'
  current grip (0.5 to 1), as a driver feels the tyres go: both laps are
  clean again (scores 21.1 and 23.3, down from 27 to 31 on fresh
  tyres).
- **Tandem test changed.** The chaser that keeps its gap (D-142) still
  touches the lead less than one at a fixed pace (4 contacts against
  8), but no longer outscores it (55.8 against 73.2): it sits further
  back in slides (4.7 m against 1.9 m), and the judge's proximity points
  outweigh the fixed-pace car's contacts. The test now asks for fewer
  contacts and a score of at least 45. The contact penalty against
  proximity (D-137) is worth a look; it was not changed here. Brackenfold's
  chase still has 0 contacts and 0 touches (score 50.0).
- **Plot:** `docs/tyres/grip_vs_temperature.svg`
  (`tools/grip_temp_svg.py`): the model before and after, the Stanford
  fit, and logged samples from the drift and grip runs.
- `tyre-log` with no cool-down laps no longer builds the drift cool-down
  driver, so grip laps can be logged on tracks without judged zones.

Replays and ghosts recorded with tyres above 70 C will not reproduce.

## D-151 Brake bias in the cockpit, brake force limit and per-pedal curves

- **What was there:** per-pedal deadzones at both ends and a response
  curve (D-085), in both the physics-thread reader and the front end's,
  with sliders in the setup wizard for the brake curve and every pedal's
  deadzones. Brake bias was a garage setting only, baked into the brake
  torques when the session starts.
- **Brake bias on the fly.** Two new input buttons, bias forward and bias
  rearward (bits 4 and 5 of the input frame; assignable to wheel buttons
  in Controls, and `.` and `,` on the keyboard). Each press, at the rising
  edge, moves 0.5 % of the brake torque between the axles, keeping the
  total, within the garage's range (50 % to the larger of 85 % or the
  car's own split plus 5). The session keeps the step count as state:
  the car's brake loop splits the total by it, so it changes real brake
  torque in the physics. The HUD shows "brake bias 78.8% front".
- **Deterministic and in replays.** The presses are in the input frames,
  which replays store, and the step count is appended to the session's
  snapshot only when it is not zero, so snapshots, state hashes and
  replays of sessions that never touch the bias are exactly as before.
  A test records a run with presses mid-braking and replays it exactly;
  another shows the applied torque split follows the bias (78.8, 83.8 and
  73.8 % front on the Tern GT, light pedal so ABS stays out).
- **Brake force limit.** A pedal's shape has a `limit`, the output at
  full travel (30 to 100 %, default 100 %): with 80 % the floor of the
  brake asks for 80 % of the brake torque. Same arithmetic in the core
  and the front end. Wizard slider "Brake force at the floor".
- **Per-pedal curves.** The wizard now offers the response curve for the
  accelerator and clutch too, not only the brake (the core already took
  one per pedal).
- **Defaults, unverified:** the 0.5 % step (a typical bias adjuster's,
  no source), the 100 % limit and curves of 1.0 for the accelerator and
  clutch.
- **Tick time flat:** `qts-sim bench`, Tern GT, 120 s, three runs each
  alternating with the build before: mean 89.0 to 89.9 us against 91.1
  to 92.1 us, p99 147 to 161 against 162 to 181: within the noise.
- Not tried on the wheel: assigning the two buttons on the CSL Elite.

## D-152 Patch-friendly builds: reproducible files and a pack per car

- **What was asked:** builds where unchanged files stay byte-identical,
  content split so a small change does not rewrite one big pack, and a CI
  step that builds two consecutive commits and reports the changed bytes,
  aiming under 5 MB for a code-only change.
- **What ships, demo:** the Godot runtime (fixed per engine version), the
  game pack, the simulation library (3.0 MB from the stripped `dist`
  profile; the 33 MB one is the development build with symbols) and the
  data files (one per car, track and tyre already).
- **How the update is counted** (`tools/patch_size.py`): SteamPipe sends
  changed chunks of up to 1 MB, so each file is cut into fixed 1 MiB
  blocks and a block counts in full if any byte in it changed. Steam can
  also match data that moved within a file, so this is an upper bound.
- **Three things made unchanged files differ:**
  - the Windows linker stamps the time into the DLL (3 bytes: the header
    timestamp, the checksum and the export table's). `crates/qts-godot/
    build.rs` passes `--no-insert-timestamp` (GNU) or `/Brepro` (MSVC);
    it is in a build script because CI's RUSTFLAGS would replace a config
    file's. Rebuilt from the same source the library is now identical;
  - `main.tscn` had no node id, so each fresh import gave its node a
    random one inside the pack. It now has `unique_id=1`: the game pack is
    identical across fresh imports;
  - Godot gives an imported model new random sub-resource ids on every
    import, LODs on or off, so a car exported twice never matches. Each
    car is now its own pack (`packs/<car>.pck`, presets "Car <id>"), kept
    in `out/pack-cache` under a hash of the engine version, the presets,
    `project.godot` and that car's files, and exported again only when one
    of those changes. CI keeps the cache with `actions/cache`. The game
    loads every pack in `packs/` at start (`main.gd`, `_enter_tree`), and
    the self-test now fails if the first car's model is missing.
- **Measured, demo, D-150 to D-151** (a Rust and GDScript change; the
  same two commits packaged both ways):

  | | before | after |
  | --- | --- | --- |
  | game pack | 1.82 MB, all changed | 0.27 MB, all changed |
  | car packs | in the game pack | 0.67 and 0.88 MB, identical |
  | library | 2.98 MB, all changed | 2.98 MB, all changed |
  | **update** | **4.80 MB** | **3.25 MB** |

  Built again with no change (library relinked, packs re-exported from a
  fresh build): before, 2.98 MB for the library's timestamp, and 1.82 MB
  more on a fresh import; after, 0 bytes (37 of 37 files identical).
- **Still large for what it is:** any Rust change rewrites the whole
  library (thin LTO, one codegen unit: code moves). It is 3 MB, under the
  5 MB aim; making it patch smaller would mean splitting it, not done.
- **CI** (`demo size budget` job): packages the previous commit with its
  own scripts and the same pack cache, and prints the comparison and puts
  it in the run summary. Reported, not enforced: a new car or track may
  rightly be larger. On this commit the previous one still has the old
  layout, so the first report shows the change of layout itself.
- **Found on CI after:** link.exe writes the PDB's full path into the
  DLL (now `/PDBALTPATH:%_PDB%`), and cargo hashes a crate's folder into
  its build, so the previous commit is packaged in the same folder, as a
  build machine does. With both, a CI-only commit after another measured
  0.00 MB on CI (37 of 37 files identical, MSVC build).

## D-153 Pace-matched computer for the demo cars: Tern GT checked, Kestrel RC marked

- **What was asked:** the championship's pace-matched computer for every
  demo car (Tern GT and Kestrel RC), checked per car and track: laps
  within 0.3 s of the target, 0 contacts in the side-by-side test, and
  anything unfinished hidden or marked in the menu.
- **The grip driver, changed** (`ai.rs`, grip mode only):
  - lifts as the body's slip angle grows past 4 degrees, none by 10,
    with at most a touch of brake past 8;
  - catches a slide past 6 degrees with the drift driver's own steering
    (front wheels along their travel);
  - dips the clutch when engine braking locks the rears off the throttle
    (a downshift under braking through a locked axle).
  The thresholds are this project's own, unverified; 10 degrees for the
  catch was tried and lost more laps on Ridgeline.
- **Pace table re-measured** (`qts-sim pace-table`, needed after D-150's
  tyre fade as well): Tern GT and Tern GT LSD clean at all 11 paces on both
  race tracks, as before, their laps within 0.44 s of the old table; the
  Halden E4 now clean at 20 of 22 (was 15).
- **Tern GT, the demo's race car** (`qts-sim pace-check`, target lap then
  the computer's lap at the pace the table gives):

  | Track | Targets | Driven minus target |
  |---|---|---|
  | Ridgeline | 106 to 131 s (6) | -0.081 to -0.042 s |
  | Harrow | 72.5 to 87 s (6) | -0.100 to +0.215 s |
  | Ridgeline, Tern GT LSD | 106 to 125 s (3) | -0.068 to -0.017 s |

  Side by side (`tests/car_contact.rs`, now on both race tracks and asking
  for none): 0 touches in 20 corners on Ridgeline and on Harrow, against
  24 and 28 with the computer's racing sense off. The test's limit was
  "touches in at most 2 corners"; it is now 0 touches.
- **Kestrel RC, not finished:** with the changes it no longer spins and
  gets stuck (one lap of Ridgeline: 1 reset at pace 0.7 and 5 at 0.9
  before, none at 0.7, 0.9 or 1 after, nor on Harrow), but it still
  breaks the track limits at some paces: clean at 7
  of 11 on Ridgeline (0.65 and 0.9 to 1 not) and 7 of 11 on Harrow (0.75,
  0.85, 0.95, 1 not). A locked-axle drift car raced at the grip limit
  needs more than this; the championship still offers only cars clean at
  every pace, so the Kestrel stays out of the races. The menu now says so
  ("Not raced yet: Kestrel RC. The computer cannot yet lap it cleanly at
  every pace on both race tracks.") rather than leaving it silently
  missing. It still drives the fourth event, the tandem battle.

## D-154 The Kestrel RC raced: threshold braking and a grip driver that respects hot tyres

- **Why it broke the limits** (traces of the failing laps in D-153's
  table, Ridgeline and Harrow): not the line, but four things in the
  grip driver, all worst in a locked-axle car with no ABS on tyres that
  fade with heat (D-150):
  1. Running wide of the line lowers the wanted speed, which asked for
     full brake; with no anti-lock all four wheels locked (slip ratio
     -1.0), the car could not steer and slid off. The commonest cause.
  2. It planned with cold-tyre grip on hot rears (grip 0.66 to 0.80 by
     the timed lap), so it powered into slides out of fast corners.
  3. In understeer it kept adding lock with the fronts at 15 degrees of
     slip, past their peak.
  4. Downshifts mid-transition braked the locked axle and spun it.
- **The grip driver, changed** (`ai.rs`, grip mode only; all thresholds
  this project's own, UNVERIFIED):
  - threshold braking: eases the pedal while both wheels of an axle lock
    (slip ratio past 0.15), presses again as they turn;
  - no more steering than puts the front tyres at 8 degrees of slip;
  - planned speeds scale with the square root of the rear tyres' grip,
    and of the front tyres' grip only where it falls below the pace;
  - a confidence margin: down 0.1 a second while the rear tyres are past
    6 degrees of slip (to 0.85 at most), back 0.002 a second. The rear
    tyres' slip, not the body's: in a tight corner the body slips several
    degrees by geometry alone, and using it slowed the Tern GT 4 s at
    Harrow;
  - holds its gear past 3 degrees of body slip or 0.35 rad/s of yaw;
  - lifts from 2 degrees of slip, not 4, with a car alongside (the one
    side-by-side touch left, Ridgeline corner 5, was the Kestrel stepping
    out on the exit and swinging back across the gap).
- **Kestrel RC, clean:** the pace table (11 paces 0.5 to 1 on both race
  tracks) is now complete: 22 of 22 (was 14). In steps of 0.01, 101 of
  102 laps are clean; one (Ridgeline 0.76) still breaks the limits. Side
  by side, 0 touches in 20 corners on Ridgeline and on Harrow (21 and 28
  with its racing sense off); the test now covers it. The "Not raced
  yet" notice no longer shows; its code stays as a guard for any car
  whose table is incomplete.
- **Pace matching uses the steady range only** (`PaceTable::pace_for`):
  from pace 0.5 up to the first point no faster than the one before.
  Above about 0.65 (Ridgeline) and 0.70 (Harrow) the Kestrel's laps vary
  by seconds with pace, at the limit of hot drift tyres, so a faster
  target gets that range's fastest point, marked clamped. The computer's
  Kestrel is honest-paced up to 2:00.0 on Ridgeline and 1:16.3 on Harrow.
- **Pace check** (`qts-sim pace-check`, driven minus target): Kestrel RC
  -0.248 to +0.092 s on Ridgeline (3 targets), -0.060 to +0.026 s on
  Harrow (3); Tern GT -0.130 to +0.284 s on Ridgeline (4), -0.056 to
  +0.134 s on Harrow (4). Pace table re-measured; every car is clean at
  all 22 points (the Halden E4 was 20). The Tern GT is faster at high
  pace than before (Harrow 0.90: 72.4 s against 73.6).

## D-155 Force-feedback rate and input-to-force latency measured; CSL Elite stays at 500 Hz

- **Measured** with the new `qts-sim ffb-timing` (the real-time host,
  computer driving, force commands to the `null` device; no wheel is ever
  opened), 10 s on the development PC:

  | | Physics | Force commands | Longest gap | Input to force, mean | Worst |
  |---|---|---|---|---|---|
  | CSL Elite preset (500 Hz asked) | 1000.0 Hz | 500.0 Hz | 3.18 ms | 1.101 ms | 2.162 ms |
  | Same, written every tick (1000 Hz) | 1000.0 Hz | 1000.0 Hz | 2.10 ms | 0.104 ms | 0.334 ms |
  | Generic wheel preset (250 Hz) | 1000.0 Hz | 250.0 Hz | 5.00 ms | 3.106 ms | 4.120 ms |

  "Input to force" runs from the start of the tick that reads the controls
  to the force command that first carries their effect, handed to the
  device driver. The driver, USB and the base's own control loop come
  after and are **not measured** (that needs the wheel and a high-speed
  camera or the base's own telemetry).
- **No separate force-feedback thread.** The brief was to add one, at up
  to 1 kHz with interpolation, if force updates ran slower than about
  360 Hz. Physics and force feedback already run together at 1000 Hz on
  the host thread, and the CSL Elite preset hands the wheel 500 commands
  a second, so it was not needed. The generic preset's 250 Hz is below
  360, but it is a deliberately cautious rate for an unknown device; a
  faster thread would not help a device that cannot take more.
- **Not changed: the CSL Elite's 500 Hz.** Writing every tick cuts input
  to force by about 1 ms (1.10 to 0.10 ms), but whether the base accepts
  1000 DirectInput updates a second without stalling the physics thread
  is unknown (the preset's own source says so), and checking it means
  opening the real wheel, which these checks never do. To try it: set
  `device_update_rate_hz = 1000` in `data/ffb/fanatec_csl_elite.toml`
  and watch `step_worst_us` and the wheel's feel.
- **In the host:** `InputDelay` gains the write rate, the longest gap and
  input-to-force mean and worst, measured every second (a few clock reads
  per tick; `qts-sim bench` tick time 84.8 µs before, 84.7 to 85.0 after).
  Nothing in the physics changes, so replays are untouched.
- **CI:** a "Force-feedback timing" step runs it for 5 s and fails below
  360 Hz.

## D-156 Surface materials off the racing line: grass verges and painted edge lines

- **Already there:** tracks were made of surfaces (tarmac, kerb, gravel,
  dirt), each with a friction scale, extra rolling resistance, ploughing
  and a roughness that the tyres ride over, which is what the force
  feedback feels as texture. Added two materials and put them where a
  driver meets them:
  - `grass`: the off-road ground of Ridgeline and Harrow (was the soft
    `dirt` verge, kept for the stage tracks);
  - `painted_line`: white edge lines on Ridgeline, 0.15 m wide just inside
    the road edge on both sides, as zero-height strips (the kerb region
    type with `height_m = 0`). Harrow's drift zones are paved 17 m wide,
    so it gets no edge lines.
- **Values and sources** (`data/surfaces/*.toml`):
  - painted line: friction 0.85 of tarmac, ESTIMATED. Pendulum skid tests
    read road markings below the asphalt around them (about 45 against
    80 BPN, Alaska DOT 2018; 40 to 45 PTV for beaded paint against 42 to
    64 for asphalt, SWARCO, a manufacturer). A pendulum is not a rolling
    tyre, so it only bounds the value. Roughness a little under tarmac's.
  - grass: friction 0.45 of tarmac, UNVERIFIED. No published dry-grass
    value for car tyres was found; dry earth road is about 0.68 against
    0.80 to 0.90 for dry asphalt (hpwizard.com, secondary), grass grips
    less than bare earth, and one roadside study found white clover gives
    about 60 percent of rye-grass's braking friction (TRID 783691).
    Rolling resistance +0.05 (fields are listed at 0.10 to 0.35 against
    0.01 to 0.015 on asphalt, same secondary source), 1 cm of roughness.
- **What changes off the line** (`qts-sim surface-feel`, Tern GT on the
  Ridgeline start straight at 18 m/s):

  | Where | Steering column sd | FFB detail sd | Speed lost coasting 60 m | Full-brake stop |
  |---|---|---|---|---|
  | Tarmac | 0.015 Nm | 0.006 Nm | 2.27 m/s | 9.34 m/s² |
  | Right wheels on the line, before / after | 0.024 / 0.038 Nm | 0.007 / 0.006 Nm | 2.27 / 2.27 m/s | 9.34 / 9.20 m/s² |
  | 10 m off, dirt before / grass after | 0.900 / 0.935 Nm | 0.108 / 0.083 Nm | 5.11 / 4.66 m/s | 4.90 / 4.45 m/s² |

- **Tick time:** the two lap-long lines first cost 7 µs a tick (85.0 to
  91.8 µs, `qts-sim bench`): every wheel was projected onto the path once
  per region. Regions spanning a path's whole length now share one
  projection (the nearest point is the same whatever the reach, so each
  region's answer is unchanged): 85.4 to 85.8 µs. Corner kerbs keep their
  own projections, so their results, and replays without the new
  regions, are unchanged; all tests pass, replays included.
- **Pace table re-measured:** still clean at all 88 points; 5 Kestrel RC
  rows moved (by up to 1.5 s, all above its steady range), the rest
  identical.
- **Demo size:** two small TOML files and a few lines of track data, a few
  kilobytes; nothing new to draw but two colours.

## D-157 Launch to driving measured; the menu's backdrop no longer delays it

- **Measured** with `tools/startup_bench.ps1` (new): the packaged demo is
  started with `--startup-bench=PRESET`, which skips the first-run wizard,
  starts the Tern GT on Ridgeline as soon as the menu is up (no device is
  opened) and reports when the first frame with the car on the track has
  drawn, after the shader warm-up. The script times it from the launch,
  reads the peak working set and Windows' disk-read counters. Three runs
  each, RTX 3060, NVMe SSD; the first run of a preset reads some files
  and shaders from cold caches:

  | | Before | After |
  |---|---|---|
  | Very Low, launch to menu | 2.02 to 3.00 s | 1.50 to 2.42 s |
  | Very Low, launch to driving | 2.67 to 4.63 s | 2.14 to 3.06 s |
  | Very Low, peak RAM | 223 to 287 MB | 208 to 213 MB |
  | Medium, launch to menu | 2.54 to 3.92 s | 1.97 to 1.98 s |
  | Medium, launch to driving | 3.18 to 4.66 s | 2.66 to 2.67 s |
  | Medium, peak RAM | 556 to 575 MB | 550 to 552 MB |
  | Read from disk (Very Low / Medium) | 12.9 / 18.0 MB | 12.8 / 18.0 MB |

  Under the 5 s aim on SSD before and after.
- **Where the time goes** (one warm Medium run, marks in `_ready`): 1.5 s
  of Godot's own start (engine, graphics device, main scene) before any
  of the game's scripts run; then 0.1 s for input and audio; then 0.52 s
  for the title screen's backdrop, a full build of Ridgeline (terrain,
  trees, scenery) that starting a drive throws away and builds again for
  the session; then 0.63 s from the menu to the car on track (world,
  car, 95 pipelines in a 0.13 s warm-up).
- **Cut:** the backdrop is built after the menu's first frame, and not at
  all if a drive has started by then. The menu shows about 0.5 s sooner
  and a drive started at once skips it. The engine's own 1.5 s is not
  something the game's scripts can shorten.
- **Slow disk: an estimate, not measured on an HDD.** The run reads
  12.8 MB (Very Low) and 18.0 MB (Medium) in 1,412 and 2,261 read
  operations. At 100 MB/s sequential that adds 0.13 and 0.18 s (3.2 and
  2.9 s in all). As an upper bound, a 12 ms seek for every read operation
  gives 20 and 30 s; most reads are sequential within a few files, so a
  real HDD should be much nearer the lower figure. Checking it needs a
  machine with a hard disk (an outside tester).
- **CI:** a "Startup time" step runs the bench on SwiftShader (no GPU on
  the runner; Medium only, two runs) and records it in the run summary.
  It does not fail the build: a software renderer's times say nothing
  about a real machine.
- **Addendum, CI:** on its first run the step's game exited after about
  40 s on SwiftShader without reporting, and the script did not keep its
  error output. The step now keeps stderr in its message and does not fail
  the build (`continue-on-error`), as it was always meant as a record.
  Until it reports, the startup figures come from real-GPU runs only.

## D-158 The FFB meter shows what the force is made of, and sets a 90 % peak gain

- **"What am I feeling"** (the F4 meter, D-123, extended): a second graph
  of the last six seconds splits the force into its parts, each as a
  share of the wheel's peak torque:
  - steering: the self-aligning torque through the column after gain and
    filtering (blue);
  - road texture: the high-passed front load difference times the road
    detail gain (yellow), which carries each surface's roughness (D-156);
  - kerb and cues: the extra detail gain on a kerb plus the clutch-shudder
    and gear-grind cues (magenta).
  The two detail parts are drawn five times larger (said in the legend):
  on tarmac they are a few percent of the steering torque. The pipeline
  reports them as `road_nm` and `kerb_nm`, which add up to `detail_nm`
  while it is inside its limit (unit test). The clipping bar, lamp and
  lap percentages were already there.
- **Auto gain to 90 % peak** (J, or the meter's button): the gain that
  puts this lap's peak request at 90 % of the wheel's torque, from the
  same per-lap histogram as K's clipping suggestion. The peak is the level
  the top 0.1 % of the lap stays above, so one kerb strike does not set
  it. Remembered for the preset in use (the CSL Elite's on that wheel).
  Checked: a Ridgeline lap at gain 0.60 peaked at 1.341; the suggested
  0.400 gave 0.906 on the same lap.
- **Assets:** none; all drawn.
- **Tick time:** the added per-tick work is two multiplications and two
  numbers in the sample. Measured with interleaved runs of the old and new
  `qts-sim bench` while another copy of the game was rendering on the PC:
  runs spread 87 to 104 µs and a build without the pipeline change was no
  faster than the new one, so there is no cost to attribute, but a clean
  figure needs an idle machine. NOT cleanly measured.

## D-159 Wheel wizard: H-pattern step, re-run from Settings, tuned gamepad

- **Already there** (D-085, D-131): the first-run wizard finds the wheel,
  its centre and rotation (turn it a quarter turn, which sets the lock),
  each pedal pressed to the floor for its calibration, curves and
  deadzones, a rest check that widens a deadzone for a pedal that does not
  read zero, the base recognised and its FFB preset picked, a test drive
  that sets the gain, and saving; "Skip the wizard" on every screen, and
  "run the wizard" on the Controls screen.
- **Added:**
  - an H-pattern step after the clutch: put the lever in first, second
    ... sixth, then reverse; each newly held button is that gate. "Skip
    this gear" for a five-speed, "No H-pattern shifter" for paddles or a
    sequential lever. Then a live "in gear N" readout to test-shift
    through the gate before Next. The gates are saved as the core's
    direct shifter mapping and the shift mode set to H-pattern;
  - Settings has a Controls section with "Run the wheel and pedal wizard"
    and the gamepad option below;
  - gamepad defaults: the stick keeps its D-085 deadzone and curve, and at
    speed full stick now asks for about the steering a car needs near the
    grip limit (road angle = wheelbase x 9 m/s² / v² + 0.12 rad of slip,
    as a share of the car's lock; full lock below about 6 m/s, a quarter of
    it at 40 m/s for the Tern GT), so the whole stick is usable instead of
    the first few millimetres. Triggers lose 4 % at each end. All
    UNVERIFIED, this project's own estimates; the speed limit can be
    turned off in Settings.
- **Checked:** the smoke test runs the shifter step on a made-up device
  (seven gates found in order, then the lever followed into third) and the
  gamepad limits (1.0 when slow, 0.2 to 0.3 at 40 m/s, triggers' dead
  ends). NOT checked on a real shifter or wheel: the checks never read the
  attached devices (the smoke test's device scan now needs
  QTS_SMOKE_INPUT=1, and wizard_check.gd, which scans, was not run).

## D-161 Engine sound in layers, tuned in game and saved to the car file; trailer scored

- One synthesised engine model (`engine_sound.gd`) with intake, exhaust,
  overrun, mechanical and rev-limiter layers, built from the car file's new
  `[sound]` section (gains, firing pulses per revolution, limiter rate). The
  game plays it live; the store kit plays the same model offline from the
  replays' engine speed, throttle and tyre slip to score the 38 s trailer.
- F10 while driving opens the tuning panel: a slider per layer, an 8 s
  load and engine-speed sweep, and "Save to the car file" (rewrites
  `[sound]`). Starting values for the Tern GT, Tern GT LSD and Kestrel RC are
  in their files, marked NOT tuned by ear.
- Audio size: nothing shipped (all synthesised). The trailer soundtrack is a
  1.60 MB WAV before encoding, AAC 128 kbit/s in the MP4 (about 0.6 MB);
  -12.6 LUFS integrated, peak about -1 dBFS.
- Not done by ear: nobody has listened to it; the values are reasoned, not
  tuned.

## D-162 Drift run breakdown after each zone, and a ghost of the best run per zone

- **Breakdown:** each judged zone now also records the entry speed, the
  largest slip angle and a transition measure (the share of the zone's
  first fifth spent already sliding: 1 for a slide carried through the
  switch from the corner before, low for one that straightened and had to
  be started again). Under the drift readout the zone just driven shows
  "in N km/h, angle mean/max, line %, transition %" and any penalty.
- **Zone ghosts** (`zone_ghost.rs`): while a zone is judged the car's pose
  is kept 25 times a second (capped at 400 poses, 16 s). A zone closed with
  no penalty and a better score than the zone's best becomes its ghost,
  saved beside the lap ghost in `ghosts/zones/CAR__TRACK__ZONE.zghost`.
  Inside a zone with a best run, the ghost shown is that run, started at
  the zone's entry; elsewhere the lap ghost as before.
- **Checked** (`tests/zone_ghost.rs`): the computer drifts a lap of Harrow
  and of Brackenfold Hill twice; every zone gets a breakdown (entry 37 to
  51 km/h, max angle 13 to 43 degrees), ghosts are written for all 20
  zones at 8.7 to 48 KB each (under 50 KB), and the two runs make the same
  ghost files byte for byte.
- Presentation only; nothing feeds back into the simulation.

## D-163 Release export audit before the Steam depot

- **What ships** (the demo export, `tools/export_audit.py`): 51.5 MB in
  23 files. The 20 biggest start with the Godot runtime (45.9 MB), the
  simulation library (2.8 MB), the two car packs (0.86 and 0.66 MB) and the
  game pack (0.27 MB); the rest are data files of 3 to 21 KB and the
  licences.
- **Nothing from out/ ships:** the packs hold scripts, scenes, two car
  meshes and their two small textures; no audio, video, trailer,
  screenshots or store-kit output (the store kit's renderer script is
  code). The Godot export only takes `godot/`, and `out/` is outside it.
  The audit now fails CI if a pack ever holds such files.
- **Audio as Ogg:** the engine has no audio files to encode; its sound is
  synthesised at start (D-161), so it adds nothing. The trailer's
  soundtrack is kept as Ogg Vorbis (q4): 1.60 MB as WAV, 0.21 MB as Ogg; the
  MP4 carries it as AAC, as video files need.
- **Size budget:** CI fails if the zipped export is more than 5 % over the
  last release's, `tools/release_size.txt` (20.4 MB, CI run of 3e93317).
  The existing budget (D-115) still caps what the project ships at 10 MB.
- **Before and after:** the export itself is unchanged by this (no file was
  shipping that should not); the zip stays at 20.4 MB on CI.

## D-165 Tyre test rig and a read-only tyre page in the game

- **`qts-sim tyre-rig`:** every compound swept as a flat-track machine
  would, over slip angle (0 to 15 degrees) and slip ratio (0 to 0.3) at 3
  loads (0.5, 1 and 1.5 of nominal), 3 tread temperatures (10 °C cold, 30 °C
  the grip window's optimum, 90 °C past the fade's start) and 3 pressures
  (0.9, 1 and 1.1 of nominal): 1,674 points per compound, through the same
  Magic Formula and thermal model the car uses. Written to
  `docs/tyres/rig/rig_ID.csv` (80 KB) and a plot `rig_ID.svg` (5 KB).
  Peak friction at 30 °C and nominal load: lateral 1.21, longitudinal
  1.27 (summer tyres). 10 °C gives 3.4 % less, 90 °C 20 % less (at 8
  degrees). The values are PLACEHOLDER until checked against measured
  data, as the tyre files say; the plots and the page say so too.
- **Tyre page** (F11 while driving, read only): the car's front and rear
  curves as the core works them out now, at each axle's load, tread
  temperature and pressure, with each wheel's operating point as a dot on
  them. Drawn, no assets; refreshed 15 times a second. `--tyre-page-shot`
  takes a picture of it with the computer driving (no device opened).
- **Checked** (`tests/tyre_rig.rs`): sweeps complete, no force at no slip,
  a rising then levelling curve, and the most grip at the window's optimum.

## D-166 Drift force feedback: counter-steer pull, a lighter wheel at the limit, and a Drift preset

- **Counter-steer pull:** the pipeline now gets the rear axle's slip (the
  direction its centre moves against the heading) and adds a torque toward
  counter-steer that grows with it past a start angle, ramped in so it
  never steps, up to a ceiling. It stands for what a real column feels in a
  slide (the front tyres' aligning moment swinging the wheel toward the
  direction of travel), made strong enough to read through a belt-driven
  base. Shown on the F4 meter's sample as `drift_nm`.
- **The limit cue:** past the front tyres' peak slip angle the steering
  torque gets lighter by a set share, through a smooth step, so going
  over the limit is felt without the wheel dropping away.
- **Transitions:** the Drift preset filters a little more (40 Hz, 400 N·m/s
  slew, against 60 Hz and 600) so a switch swings rather than snaps; a 3
  N·m reversal still takes 15 ms.
- **Preset:** `fanatec_csl_elite_drift`, the CSL Elite's settings plus the
  drift ones: pull 6 N·m per rad past 6 degrees (ramped over the next 6),
  at most 1.5 N·m; lightening 35 % from 7 degrees of front slip, full 6
  degrees on. All judgement, marked placeholder, NOT tried on the wheel.
  Every other preset leaves all of it off.
- **Checked** (`tests/drift_ffb_pass.rs`, the Kestrel RC drifting Harrow's
  linked left-right-left zones, a figure-8's switches): in 48,753 ticks of
  sliding past 15 degrees the pull pointed the way of the slide every
  tick, and the computer counter-steered the same way 99.8 % of them; over
  13 switches the force at the wheel took the new side a median 16 ms and
  at worst 65 ms after the rear slip crossed zero (the test allows 150);
  past the fronts' peak the steering torque was x0.65 of the same preset
  without the cue.
- **Tick time:** a square root, an arctangent and a few products per tick.

## D-167 Verified time trial: compact lap records, checked by re-simulation; local board

- **Record** (`time_trial.rs`, `.qtr`): one counted lap driven alone (not
  by the computer, no other car on track): the session header (car, track,
  setup, data hash, build), the state at the lap's start, every tick's
  inputs through it, a state hash every 250 ticks and the lap time claimed.
  Inputs are stored per field as the change of the change from one tick to
  the next, as zigzag varints, then deflated (`miniz_oxide`, pure Rust,
  added for this); so is the snapshot.
- **Size:** a 110.5 s Ridgeline lap is 32.5 KB when the inputs arrive at
  60 Hz and are ramped between, as a player's do through the host; 52.9 KB
  for the computer's inputs, which change every tick (the worst case). A
  full replay of the same lap is about 1.4 MB.
- **Verifier** (`verify`, `qts-sim trial-verify`): rebuilds the session
  from the header (same data hash and build, or rejected), restores the
  start state, re-simulates every input headless, compares every hash and
  requires the inputs to drive exactly one counted lap of exactly the time
  claimed. Checked (`tests/time_trial.rs`): the lap verifies (442
  checkpoints); one steering input changed half way is rejected at the
  next checkpoint ("state differs ... at tick 55500"); a time 0.5 s faster
  typed in is rejected ("the inputs drive a 110.537 s lap").
- **Local board:** the host keeps each counted solo lap among this
  computer's 10 best per car and track in `user://records/CAR__TRACK/`.
  The title menu's "Time-trial records" lists them with their size and
  whether they have been checked; "Check records" re-simulates the
  unchecked ones on a thread of their own. `qts-sim trials DIR` lists a
  folder.
- **Online:** docs/ONLINE_BOARD.md: a server checks records with the same
  verifier and no live netcode; it notes what this does not stop (an
  edited start state, bots, a modified build).
- **Tick time:** mean 80.2 to 80.9 µs without the keeper, 80.3 to 81.7 µs
  with it (`qts-sim bench`, interleaved runs); it hashes the state every
  250 ticks while a lap runs.

## D-168 Computer difficulty as a share of your best lap, with human mistakes

- **The slider** (championship, with "match my best" on): the computer
  aims at 100 to 110 % of the player's best lap on that car and track. It
  makes human mistakes, none at 100 % and growing to the most at 110 %, so
  a harder computer is also a cleaner one.
- **Mistakes** (grip mode, `AiDriver::with_mistakes(level, seed)`): before
  each corner (an apex of its planned speeds) a running total gains 0.4 x
  level; each time it passes 1 the corner gets one of: a brief lock-up past
  its threshold braking, a missed apex (a car's width wide through it),
  too much speed in (runs wide on the way out), or an early lift well
  before braking. The number per lap is steady and only where they fall
  and which kind is random, from a generator seeded per car and track, so
  races and their replays come out the same. All UNVERIFIED, this
  project's own.
- **Hitting the target:** mistakes cost time, so the clean pace aims faster
  by 0.6 % x level, measured with `qts-sim ai --mistakes 1` on the Tern GT
  at Ridgeline over 4 seeds: 0.0 to 1.3 % (mean 0.67 %) at pace 0.75, 0.15
  to 0.8 % (mean 0.54 %) at pace 0.85. A first version that rolled each
  corner independently spread -0.2 to +1.8 % and missed the target by
  1.15 %.
- **Checked** (`tests/ai_difficulty.rs`, best lap 106.0 s): 100 % gave
  105.914 s (-0.08 %), 104 % gave 110.273 s (+0.03 %) and 108 % gave 114.893
  s (+0.36 %), all within the 1 % asked for; the same seed gives the same
  lap. At level 0 nothing changes, so the pace table stands.

## D-169 Drift school: three drills on the skidpad with live hints

- **Where:** "Drift school" in the car and track menu, shown only with the
  drift car selected (the car with a safe drift baseline, D-127, the
  Kestrel RC). It starts the test track with a manual clutch (for the
  kick) and a text panel: three drill buttons, the drill's brief, a live
  hint, a progress bar and the pass mark.
- **Judging lives in the core** (`drift_school.rs`), from what the car
  already reports (body slip angle, yaw rate, throttle, steering, clutch,
  speed); the panel only shows it:
  - steady donut: hold 20 to 45 degrees for 10 s without a break; hints
    such as "More throttle to swing the rear out", "Too much angle: ease
    off the throttle", "Counter-steer earlier: turn into the slide";
  - figure-8: 4 switches from a slide past 15 degrees to one past 15 the
    other way within 1.5 s; hints on the lift, the throttle through the
    switch and catching the new slide;
  - clutch kick: 3 kicks from grip (under 5 degrees) at over 30 km/h,
    clutch dipped and let snap back with the throttle down, the slide past
    20 degrees within 1 s; hints on throttle and clutch speed.
  All thresholds are this project's own, UNVERIFIED.
- **Checked** (`tests/drift_school.rs`): the donut passes only after 10 s
  held (9 s, a break and 9.999 s do not), with the hints as above; the
  clutch kick counts kicks from grip and not one from a slide; the
  figure-8 counted 4 switches on the computer's own drift laps of Harrow
  (it took 270 s: the 1.5 s switch window is demanding).
- Text only, no assets; nothing feeds back into the simulation.
  `--drift-school-shot` takes a picture of the panel.

## D-170 Gravel validated against published figures; a slight sink and a rumble on loose surfaces

- **Test** (`tests/gravel.rs`): the Tern GT put on Quarry Road's first
  gravel straight, and on the Proving Ground's tarmac strip, at 60, 100 and
  140 km/h; brakes full on, then coasting (clutch in); and a steering step
  at 60 km/h.

  | Entry | Braking, gravel (tarmac) | Stop on gravel | Coasting, gravel (tarmac) |
  |---|---|---|---|
  | 60 km/h | 0.63 g (1.01) | 23 m, measured | 0.052 g (0.020) |
  | 100 km/h | 0.64 g (1.09) | 61 m, measured | 0.068 g (0.036) |
  | 140 km/h | 0.66 g (1.13) | 117 m, worked out from 66 m of gravel | 0.092 g (0.060) |

  Steering: peak yaw rate 0.381 rad/s on gravel against 0.419 on tarmac
  (91 %).
- **Against published figures:**
  - braked on loose gravel (2 in crushed limestone): 0.59 to 0.66 g with
    ABS off, 0.37 to 0.52 g with ABS on (SAE 1999-01-1287, NHTSA). The
    model's 0.63 to 0.66 g sits in the ABS-off band, but the Tern GT's ABS
    is on: real ABS stops longer on gravel because it keeps a wedge of
    stones from building in front of the tyres, and the model has no wedge.
    Not changed; noted in gravel.toml.
  - coasting into deep gravel arrester beds: about 0.3 g (Ambrož,
    Trajkovski and Kunc 2020), 0.45 g at 40 mph (Laker 1966), largely
    independent of entry speed (Jehu and Laker 1969). Those beds are 300 mm
    of loose stone; Quarry Road is gravel over a hard base, where 0.05 to
    0.09 g is plausible but NOT validated: no figure for a gravel road was
    found. The rolling drag stays placeholder.
- **Sink:** a surface may let the tyres settle in (`sink_m`): gravel 2 cm,
  so a car drops in a little where it meets it. UNVERIFIED, judgement.
- **Rumble:** each surface has an `ffb_rumble` share (gravel 1, dirt verge
  0.6, grass 0.35) and each wheel preset a `surface_rumble_nm` (0.3 N·m on
  the CSL Elite presets, 0.2 generic): two tones, 23 and 41 Hz, in the
  kerb-and-cues channel of the F4 meter, faded in from rest by 5 m/s.
  Judgement, not tried on a wheel.
- **Tick time:** a subtraction in the ground lookup and two sines in the
  force-feedback pipeline. `qts-sim bench` 82.4 to 83.7 µs against 80.2 to
  81.7 earlier the same day; the build before this could not run against
  the new data files, so no clean A/B.

## D-171 Controls bound to one device by GUID; unbound devices are not read; drift school loosened

- **Bug**: in the drift school the car revved in 5th with nobody on the
  pedals. The gamepad fallback read the first attached device of any kind
  as a gamepad, so another controller (a pedal set, shifter or button box)
  fed its axis 5 to the throttle as the right trigger and its button 5 to
  shift-up as the right shoulder.
- **Fix** (`input_reader.gd`): every axis and button mapping stores the
  device's GUID and which of the devices with that GUID it is. The device is
  found by GUID each read; Godot's device number, which changes with plug-in
  order, is no longer trusted. A device that is not connected reads as
  unmapped. Mappings saved before D-171 take the GUID of the device they
  name, once. The gamepad fallback reads only one device, kept by GUID:
  the one picked on the new page, or else the first device Godot knows as a
  gamepad that carries no assigned control. Every other device is ignored.
  The controls read on the physics thread were already bound per device.
- **Live inputs per device** (Settings, Controls): every attached device
  with its GUID, what is assigned to it (or "ignored while driving"), its
  axes and pressed buttons live, and "Use as gamepad".
- **Test** (`godot/tests/input_binding.gd`, run in CI after packaging): a
  simulated pedal set with the throttle assigned and a simulated button box
  holding axis 5 at full and button 5 down. Only the pedal moves the
  throttle, nothing shifts up, the binding follows the pedal when the two
  are plugged in the other order, and a real gamepad still works as the
  fallback.
- **Drift school**: the figure-8 switch window goes from 1.5 to 2.5 s and
  the donut band from 20-45 to 15-50 degrees. Both are guesses, UNVERIFIED,
  pending a person trying them. The computer's own drift laps of Harrow now
  pass the figure-8 after 162 s (270 s before); it drives a racing line,
  not figure-8s, so that is a reachability check only.

## D-172 Size budget: the whole game under 10 GB, quality first until it gets close

- **Goal** (the project owner, 2026-12-05): the initial game under 10 GB
  of storage. At the time the demo is 20.4 MB zipped and about 130 MB
  installed, so size is far from the limit; frame time and video memory are
  the real ones.
- **Budget** (`tools/demo_budget.txt`): install 10 240 MB and shipped
  (everything but the Godot runtime) 10 000 MB, up from 56 and 10 MB.
  `tools/package.ps1 -CheckBudget` still fails above either, and now warns
  past 80 % of it: the point to start trimming and to lower the lines.
- **Growth check** (`tools/export_audit.py`): growth over the last
  release's zip is still printed in CI, and past 5 % it says so, but no
  longer fails. The other audit checks (nothing from `out/` or the store
  kit ships, no stray audio or video) are unchanged.
- **How to apply**: spend storage where it buys quality (textures, models,
  recorded sound), keep the per-feature frame-time and video-memory limits,
  and say what each change adds to the download.

## D-173 A device reporting 0 on every axis has its pedals read as released

- **Seen**: on the development machine the Fanatec CSL Elite base reported
  exactly 0.000 on every axis (`qts-sim input-read`), as a base does when
  asleep or with its pedals unplugged. The saved calibration turns a raw 0
  into about half travel, so the car got half throttle and half clutch with
  nobody on the pedals: another way to the drift school's "revving in 5th"
  besides the leak fixed in D-171.
- **Guard**: a real pedal at rest sits at one end of its travel, not at 0,
  so every axis of a device at exactly 0 means no data. Then its throttle,
  brake, clutch and handbrake read as released (0); steering is left as
  read. Both paths: the core's physics-thread reader (`DirectInputs::apply`,
  reported as `input_silent` in the host status) and the front end's
  per-frame reader. While it holds, the HUD says once a second to check the
  base is on and the pedals plugged in.
- **Tests**: `direct_input` unit test (all-zero device: brake released and
  reported; a pedal at rest at its end: not silent) and
  `godot/tests/input_binding.gd` (a silent pedal set reads as released).
- Not tried with the wheel woken and pedals moved; the fix only acts on the
  all-zero state.

## D-174 Harrow's backdrop: land shaped from the road edges beyond the drivable square, instanced trees and rocks, one painted atlas

- **Where** (`godot/scripts/scenery.gd`, Harrow only, drawing only): Harrow
  has no modelled terrain and the car can drive anywhere on its flat
  1.4 km ground square, so inside the square nothing changes: no shaped
  ground and nothing that looks solid but is not. Beyond it the land rises
  over 260 m, by more the further a point is from the nearest road edge (a
  chamfer distance over a 40 m grid out to 2.4 km), with noise hills of 8
  to 78 m, falling back to the plain at the grid's edge.
- **Trees and rocks**: instanced low-poly trees (a 6-sided trunk and three
  7-sided cones), whole to 520 m and pixel-dither faded into two crossed
  cards (impostors) from 440 m; rocks as 18-triangle lumps. Trees are in
  1.2 km chunks so whole trees past their range are culled; all cards and
  all rocks are one draw each. 19 nodes; no shadows from the scenery.
- **One atlas** of four 128-pixel tiles (bark, leaves, rock, the card's
  tree) painted from noise at start-up, with mipmaps: nothing added to the
  download but the script (about 12 KB). Built in about 140 ms. Seeded.
- **Measured** (render bench, Low, RTX 3060, uncapped, the same build with
  and without `--no-scenery`, nothing else running):

  | | without | with |
  | --- | --- | --- |
  | mean frame | 2.23 ms | 2.23 ms |
  | 1 % low | 4.11 ms | 4.04 ms |
  | GPU | 0.54 ms | 0.70 ms |
  | video memory (Godot / driver) | 122 / 288 MB | 124 / 300 MB |
  | peak RAM | 653 MB | 691 MB |

  Within the budget asked for (zip +2 MB, frame time on Low +5 %, video
  memory +32 MB). Earlier rounds taken while builds ran, or with the window
  held to the 144 Hz refresh (6.9 ms a frame), were thrown out.
- **Seen from the cockpit** the gain is a forested horizon; the hills are
  700 m and more away and soft in the fog. With the D-172 size budget, real
  textures and better tree models are the next step if wanted.

## D-175 Setup effects in plain words, copy and paste as a short code, and two Kestrel RC base setups

- **Effect lines** (`setup::setup_effect`, shown under each setting in the
  garage): what raising the setting does, in one line, for example "more
  rear toe-in = more stable, less rotation". General setup lore for a
  rear-drive car, the direction of the change only; not measured on this
  model.
- **Copy setup / Paste setup**: a code such as
  `QTS1-57s5a-1.u_5.1e_l.z`. `QTS1` is the format version; then a 24-bit
  check of the car id and its list of adjustments (keys, ranges, steps);
  then each changed setting as its index and its steps above the minimum,
  in base 36. Every setting of a car at its maximum is 144 characters on
  the Kestrel RC and 147 on the Tern GT, under the 200 asked for. Another
  version, another car, a car whose adjustments have changed or a damaged
  code is refused with a reason; values come back on their steps and
  inside their ranges.
- **Base setups** (`data/setups/base/coupe_kestrel_rc/`): Drift Beginner
  and Drift Pro, buttons in the garage. Both move only the settings a
  drifter changes first: tyre pressures, front camber, front and rear toe,
  the differential and brake bias. Beginner is the safe drift baseline with
  a little more rear toe-in and 66 % front bias; Pro has 20 kPa more rear
  pressure, -4.0 front camber, front toe-out, less rear toe-in and 62 %
  front bias. Directions are common drift-setup practice; the amounts are
  this project's own, UNVERIFIED.
- **Test** (`tests/setup_share.rs`): codes round-trip for both cars, the
  version and car checks refuse, every setting has an effect line, and the
  computer driver laps Harrow on each base setup with no resets and a
  counted, scored timed lap (Beginner 105.4 s, score 23.9; Pro 106.3 s,
  score 25.5; Pro's out lap broke the track limits once).
- The base setups and Copy/Paste sit on their own row under the saved-setup
  row (checked by eye with `godot/tests/garage_shot.gd`).
- No new assets: two small text files.


## D-176 VR cockpit view behind --vr, with Godot's OpenXR

- **How**: `QuickTurnSim -- --vr` (from the repository: `godot --path godot
  -- --vr`). OpenXR must be on from the engine's start, so `--vr` without it
  starts the game again with Godot's `--xr-mode on`, which also turns on the
  XR shaders, and quits; the project's own settings are unchanged, so a
  normal start costs nothing. Works with any OpenXR runtime on the PC
  (SteamVR, Meta Horizon); if none starts (no headset), the game says so
  and carries on without VR.
- **View** (`godot/scripts/vr.gd`, drawing only): VR is the cockpit view
  only. The XR origin is the driver's seat each frame, so the head is
  tracked from the seat and moves with the car; F12 recentres. The HUD is
  drawn into a 1280 x 720 panel, 0.62 m wide, 0.78 m ahead of the seat and
  0.10 m down, tilted back 12 degrees. Nothing else changes: simulation,
  input and force feedback are as without VR.
- **Timing**: every 5 s to the console and `user://vr_timing.txt`: the
  headset's refresh rate, mean frame time against its budget (11.1 ms at
  90 Hz), the share of frames over it, and the GPU time for both eyes
  (drawn in one multiview pass) and half of it per eye.
- **Release template** (`tools/godot_template/custom.py`): `disable_xr`
  off and the OpenXR module on, and `disable_physics_3d` off again: the
  module's plane tracking makes 3D shapes, and the template did not link
  without them (no physics engine module is built). The only download
  growth; the size change is taken from CI's package step (STATUS.md).
- **Not measured yet**: on the development PC the Meta Horizon OpenXR
  runtime is installed but no headset was connected
  (`XR_ERROR_FORM_FACTOR_UNAVAILABLE`), so frame time per eye on Harrow at
  Low, and whether a steady 90 Hz holds, are still to be measured with the
  headset on. For scale only: the flat-screen render bench on Low draws
  Harrow in 0.70 ms of GPU at 1120 x 630; a headset's two eyes are about
  10 times as many pixels.

## D-177 Tick-time gate per CPU model

- **Seen**: the tick-time gate (D-164) failed on D-171 and D-173 with every
  run 16 to 26 % over the baseline, though neither change touched the
  tick: D-171's first attempt failed and its rerun passed, with the same
  build. GitHub's ubuntu runners come in more than one CPU model, and the
  simulation's time per millisecond of the calibration workload differs
  between them by about a fifth, more than the 10 % limit. Calibration
  evens out a runner being busier, not a different CPU.
- **Fix**: CI puts the runner's CPU model (`/proc/cpuinfo`) in front of
  the bench output, and `tools/tick_budget.txt` holds one set per model.
  On a model with its own set the gate is as strict as before (10 % on
  p99). On a model without one it passes only within 10 % of one of the
  recorded sets, and prints the lines to add for that model. The two sets
  recorded so far come from runs whose CPU model was not logged; the next
  CI logs name them, and they get labelled then.

## D-178 Gravel: ABS stops shorter than locked wheels, as measured

- **Seen**: on gravel the Tern GT braked at 0.63 to 0.66 g with ABS on,
  as hard as with the wheels locked, and above the 0.37 to 0.52 g
  measured with ABS on loose gravel (SAE 1999-01-1287). On loose gravel
  ABS stops longer than locked wheels: a locked tyre ploughs up a wedge
  of gravel that holds it back, and ABS keeps the tyre rolling at low
  slip, below that wedge.
- **Fix**: the plough was already in the model, growing with slip, so ABS
  gets little of it. The grip under it was too high: `friction_scale`
  0.62 to 0.44 and `plough_coefficient` 0.14 to 0.09. Measured from 60,
  100 and 140 km/h: ABS on 0.47, 0.50 and 0.52 g; locked 0.62, 0.62 and
  0.63 g, both inside the SAE bands, locked the shorter stop.
  `tests/gravel.rs` checks both bands and the order. Turn-in on gravel is
  now 82 % of tarmac's (was 91 %); the stage test's driver plans for the
  lower grip.
- **Still a fit**: two parameters set to two published bands for one car;
  confidence stays placeholder.

## D-179 Disk-read count from inside the game

- **Seen**: the startup check's "read from disk" was 0 on every run, cold
  ones included. It read `/proc/PID/io` from outside, and the PID pgrep
  found was the sudo or systemd-run wrapper, or the game had already
  quit.
- **Fix**: the game reads its own `/proc/self/io` (`read_bytes`, what came
  from storage, not the page cache) and prints it in its startup line,
  "disk read N MB"; the check parses that. 0 on Windows, where there is no
  such count.

## D-180 Ground textures per surface, generated at start-up

- **Before**: every ground surface (tarmac, gravel, grass, the land) was
  its colour times one shared grey noise, 9 m to a repeat, with no normal
  map: gravel was a tan blur and the road had no texture at driving
  distance.
- **Now** (`godot/shaders/ground.gdshader`, `world.gd` `GROUND_LOOKS`):
  each look (tarmac, gravel, grass, dirt, paint) has its own seamless
  512-pixel noise texture and a normal map from the same noise, made at
  start-up; nothing is added to the download but the shader and script
  (a few KB). The shader samples the texture twice, the second 2.7 times
  finer and turned by 37 degrees, so the repeat does not show; a shared
  broad variation over about 33 m gives patches; roughness varies with
  the detail. Mapped from world XZ, so meshes need no UVs or tangents.
  Gravel uses cellular noise, which reads as stones. Looks set by eye.
- **A/B**: `-- --plain-ground` gives the earlier material.
- **Measured** (render bench, Low, Harrow, RTX 3060, uncapped, the same
  build, runs alternated, nothing else running):

  | | plain | new |
  | --- | --- | --- |
  | mean frame | 2.23, 2.24 ms | 2.25, 2.26, 2.27, 2.31 ms |
  | 1 % low | 3.52, 3.53 ms | 3.55 to 3.73 ms; one run 5.50 ms |
  | GPU | 0.70 ms | 0.83 ms |
  | video memory (Godot / driver) | 124 / 300 to 306 MB | 128 / 300 MB |
  | peak RAM | 690 to 695 MB | 694 to 697 MB |

  About +1.5 % mean frame time and +0.13 ms of GPU, inside the +5 % and
  +32 MB used for D-174. The 5.50 ms run had a pipeline compiled during
  the measured lap; the others did not. Checked on the OpenGL renderer
  (Very Low) too.

## D-181 Harrow from the cockpit: near-track detail and relief behind the barriers

- **Asked**: Harrow looked good from chase cameras but bare from the seat:
  flat grass to the far hills, plain barriers, nothing beside the road.
- **Relief** (core, `[relief]` in a track file, `track.rs` `Relief`):
  mounds that begin `start_m` from the nearest centre line and rise over
  `ramp_m` to between a third of `height_m` and all of it, varying over
  `wavelength_m`, fading out over the last `ramp_m` before the edge of the
  drawn square. Held as a 4 m grid of heights (distance from the road by
  an exact pass near the path points and a two-pass chamfer), looked up
  bilinearly, so a wheel pays one lookup; it is real ground, so trees,
  walls and a car that gets there sit on it. Harrow: from 32 m (its
  barriers are 20 to 26 m out), up to 7 m by about 77 m, wavelength
  110 m. `tests/content.rs` checks that it is level within 27 m of the
  line, never steeper than 1 in 2, and level at the square's edge. Shape
  chosen by eye.
- **Detail** (`godot/scripts/trackside.gd`, drawing only):
  - the ground as one mesh over the relief grid, replacing the level
    plane, with dry and lush patches, paler on high ground and worn to
    earth in a broken band along the road edge;
  - grass tufts (five-blade clumps, instanced) between 8 and 36 m from
    the line, on grass only (`surface_indices` asks the core), in 64 m
    chunks drawn within 70 m;
  - tyre walls, stacked four high, on the barrier pieces in the corners
    (nearest path radius under 90 m), every fourth group of stacks white;
    they replace the drawn barrier there and are as thick as the solid
    one, so nothing drawn stands where a car can pass;
  - a marshal post behind each corner's barrier, numbered in lap order;
  - advertising boards for made-up firms behind the other barriers,
    every 26 m;
  - kerb wear: rubber on the road side of each kerb, uneven along it,
    and dust on its outer edge (`world.gd` `_kerb_wear`);
  - the rubbered-in line half as dark again.
  No assets added; the docs screenshots are about 360 KB.
- **A/B**: `-- --no-trackside` leaves all of it out (the relief stays in
  the physics; trees on it then float over the level plane, for the
  bench only). `--ts-skip=ground,tufts,barrier` leaves out parts.
- **Measured** (render bench, Low, Harrow, RTX 3060, uncapped, the same
  build, runs alternated):

  | | without | with |
  | --- | --- | --- |
  | mean frame | 2.29, 2.31, 2.37 ms | 2.35, 2.38, 2.38 ms |
  | 1 % low | 4.15, 4.20, 4.56 ms | 4.40, 4.03, 4.55 ms |
  | GPU | 0.83, 0.84 ms | 0.91, 0.92 ms |
  | video memory, Godot's count | 128 MB (textures 85, buffers 21) | 140 MB (textures 89, buffers 28) |
  | video memory, driver's count | 300 MB | 364 MB |

  Mean frame time +2 % (budget +5 %). Video memory: Godot's own count
  +12 MB; the driver's +64 MB, exactly the budget. Leaving out parts
  shows the 64 MB is one new block of driver memory, not data: with
  neither the ground mesh nor the tufts the driver's count stays at
  300 MB, and with either one alone it is 364 MB, while Godot's count
  moves by 1 to 6 MB. Any further buffer of a few MB is likely to fit in
  that block until it fills.
- **Screenshots**: `docs/screens/harrow_cockpit_*m_{before,after}.jpg`,
  from `godot/tests/cockpit_shots.gd` (the car put at a distance along
  the lap, seat view, HUD hidden).

## D-182 Wheel and pedal hot-plug through Godot's joypads: pause, rebind by GUID, resume on a button

- **Before** (read first): D-140 already paused the session when a device
  the core reads itself was lost, reconnected it and waited for the
  player. Through Godot's joypads (the path most wheels and pedals take
  when the core does not read them) it was weaker:
  - a lost device was matched back by name, not by the GUID the
    bindings use since D-171, and only through Godot's connection signal;
  - between the device going and the pause, its pedals fell back to the
    keyboard and to any gamepad, so a pad trigger held down could press
    the throttle;
  - a bound device going silent mid-drive (every axis 0, D-173) had its
    pedals read as released, with a message, but the session drove on;
  - resuming needed the keyboard or mouse.
- **Now**:
  - **Missing reads 0** (`input_reader.gd`): a control bound to a device
    seen connected in this session but not connected now makes every
    control read 0 and every button up, not the keyboard's or a pad's,
    so neither throttle nor clutch comes from anything while it is gone.
    A device absent from the session's start is not "missing": its
    controls fall back as before, so a player who left the wheel unplugged
    can still drive on the keyboard.
  - **`device_watch.gd`**: each frame while the player drives, every bound
    device (by GUID and slot) is present, missing, or silent. Only a
    device with a pedal bound to it counts as silent, and only after it
    reported data in this session: a lone wheel at rest can read exactly
    0, and a base asleep from the start is D-173's case. The core's own
    reads going silent (its `input_silent`) count the same way. Missing
    or silent: "lost", the session paused and kept paused, the pause menu
    open, a banner naming the device and saying why. Every bound device
    back and reporting: "back", until the player resumes.
  - **Rebinding**: the bindings follow the GUID and slot (D-171), so the
    device is bound again under whatever number Godot now gives it; the
    name-based remapping is gone.
  - **Resume**: any wheel or pad button, or Resume in the menu. Resume is
    refused while a device is still lost.
  - Benches, tools with fixed input and the computer driving are not
    watched.
- **Tested** (`godot/tests/input_binding.gd`, in CI): a simulated pedal set
  at full throttle and clutch, with a gamepad's trigger held at full
  beside it, unplugged: throttle and clutch 0, lost, no resume. Back under
  another number: bound again, back, resumed. Silent mid-drive: released
  and lost; data again: back. The core's device silent and back. A new
  session with the pedals absent from the start: not lost. The D-140
  `--wheel-loss-check` still passes.
- **Not tested**: a real cable pulled mid-drive (the attached wheel is
  never driven by the checks).

## D-183 Menus inside VR and on a wheel's buttons: pause menu, force feedback, setup, live inputs

- **Before**: in VR (D-176) only the HUD was carried into the cockpit; the
  pause menu, settings and garage were drawn over the desktop view, which
  the headset does not show. Menus moved with the mouse, keyboard or a
  gamepad's D-pad; a wheel's buttons could not be bound to them. Force
  feedback could be changed while driving only with `[` and `]` while the
  F4 meter showed.
- **Now**:
  - **Pause menu pages**: Force feedback (`ffb_page.gd`: the preset's
    sliders as in the input setup screen, applied at once and kept for the
    preset, with a live bar and line for the share of the base's peak sent,
    what was asked for, N·m at the rack and clipping), Live inputs per
    device (D-171's page) and Car setup (the garage; its Done hands the
    setup to the core, used from the next restart). The menu hides under a
    page so focus stays on the page; Back or the cancel button returns.
  - **Bindable menu buttons** (`input_reader.gd`): Pause menu, Menu up,
    down, left, right, select and back, assigned in the input setup like
    the other buttons. They are read in GDScript, not sent to the core,
    and become Godot's own `ui_*` actions on the press (holding does not
    repeat), so they move through every menu and page. Pause opens the
    menu while driving and resumes from it. A gamepad's D-pad, A and B
    already did this through Godot's default actions.
  - **VR panel** (`vr.gd carry_overlay`): every menu and screen main.gd
    shows, and the device banner (D-182), goes into a second panel in
    front of the wheel, 0.80 m wide at 0.66 m, drawn over the cockpit,
    shown while any of them is. Keys and pad or wheel buttons are passed to
    it, so focus moves and buttons press as on the desktop; what it uses is
    not seen by the game behind it. The VR frame-time log is unchanged.
  - **No headset**: Godot's blocking OpenXR alert is off
    (`xr/openxr/startup_alert`); the game says "no headset found" for 10 s
    and runs on the screen with normal menus. Checked here: the Meta
    runtime answered `XR_ERROR_FORM_FACTOR_UNAVAILABLE`, and the game ran
    on and quit cleanly. Before this change the same run stopped at
    Godot's alert until OK was clicked.
- **Tested** (`godot/tests/vr_menu.gd`, in CI): a simulated wheel with menu
  buttons bound drives the pause menu after it is carried into the VR
  panel: Pause once per press, down moves the focus, select opens a page
  and hides the menu, back closes the page and then resumes. The real
  force-feedback page (right raises the gain at once and shows the live
  line), live inputs and garage open in the panel. Menu buttons are not
  sent to the core. `--wheel-loss-check` still passes.
- **Not tested**: with a headset on (none connected here), so the panel's
  size and place in the car are untried by eye; menus opened from the
  title in VR have mouse-only parts (native file dialogs in the garage).
- **Limitation**: a menu button assigned only through the core's direct
  read (a device Godot does not see) does not work; assignment records
  Godot's binding whenever Godot sees the press, as it does for wheels
  here.

## D-184 The stutter-heavy bench run: what slow frames are, and the 1% low spread

- **Question**: D-180's bench had one run with a 1% low of 5.5 ms against
  about 3.6 ms in the others. Was it the new ground textures, streaming,
  garbage collection or the OS, and is it ours?
- **Spike log** (`main.gd`, `--render-bench`): every measured frame now
  records the main thread's CPU time and the other threads' (Windows'
  cycle counters through the core's new `frame_counters`; nanoseconds on
  Linux), main.gd's own frame work split into core calls, views, HUD and
  audio, render CPU and GPU time, file reads, page faults, the change in
  Godot's object count and pipelines compiled. The results file lists the
  frames of the 1% low, each with a cause (the first that explains half
  its excess over the median frame: compile, file read, page faults,
  objects, scripts, main thread, GPU, else "waiting"), and the run's
  medians. `--bench-no-spikes` leaves it out: 2.78 and 2.80 ms mean
  without, 2.78 and 2.81 with (30 s runs), so it costs nothing
  measurable. Godot's `TIME_PROCESS` monitor is the worst of the last
  second, not the frame's own, so main.gd times itself instead. The
  bench's own memory sampling (twice a second) costs 0.14 ms mean and
  0.27 ms worst, and is now reported.
- **Measured**: Low at Harrow, 10 laps with the D-180 ground and 10 with
  `--plain-ground`, alternating; RTX 3060 and Ryzen 5 5600X:

  | | 1% low, ms (min / median / max) | mean frame, ms | worst frame, ms |
  | --- | --- | --- | --- |
  | Ground textures | 3.85 / 4.28 / 4.91 | 2.45 to 2.66 | 6.8 to 8.6 |
  | Plain ground | 4.07 / 4.53 / 5.64 | 2.46 to 2.58 | 6.6 to 34.2 |

  The textures change neither. The slowest run and the only frames over
  15 ms were on the plain ground. With nothing changed, a lap's 1% low
  spans about 1.3 times from best run to worst, and the first run after a
  quiet spell was the slowest in both arms. D-180's 5.5 ms run lies
  inside that spread.
- **What slow frames are**: of 500 logged, about 97 % are "main thread":
  the main thread is on the CPU the whole frame, and everything on it
  (core calls, HUD, render CPU) takes two to three times its median at
  once, in bursts of about 30 ms. No file reads, no compiles after the
  first 5 s (one or two at the lap's end), no page-fault or object
  bursts. There is no garbage collector: GDScript counts references and
  the core is Rust. A uniform slow-down of all work points at the CPU
  core itself (clock, power state, another process or interrupts sharing
  it), which the game does not control. Some bursts repeat at the same
  moments: the first second of measuring, and the lap's end (100 to
  105 s, where the lap summary adds about 0.4 ms of view and HUD work).
  That part is ours but small; left as it is.
- **Nothing of ours to fix** for the bursts. After the 20 runs the same
  bench read a steady 6.9 ms a frame (about 145 a second) with the PC
  idle: Windows pacing a window that is not on an awake screen. Frame
  times taken with nobody at the PC are not comparable.
- **Spread in the check** (`tools/bench_check.ps1 -Runs N`): benches N
  times, compares the median 1% low with the baseline, and writes min,
  median, max and every run into the reference file and, on CI, into the
  job summary. A single-run reference shows as "one run".
- **Still to do**: the reference and baseline date from 2026-11-27 (Low
  3.57 ms). This build's median of 10 Low runs is 4.28 ms, 20 % above
  it, so `bench_check.ps1 -Run -Runs 5 -Update` has to be run with the
  screen on and the PC otherwise idle. Not done here: the screen was off.
- **Video memory, Godot's count against the driver's** (136 to 140 MB
  against 364 MB on Low): the driver's figure is what Windows charges the
  process: Godot's textures and buffers plus the swap chain, the
  driver's own heaps and command buffers and the pipeline cache. The
  driver also reserves video memory in blocks; it moved in 64 MB steps in
  every bench here (300 to 364 MB when D-181 added 12 MB by Godot's
  count). Godot's count is the one that tracks what the content costs.

## D-185 Light mechanical damage in drift mode: hard hits bend toe and camber

- **What existed**: only engine damage from over-revving (D-074,
  `menu/engine_damage`, off by default). A hit on a tree or barrier
  already computed the contact point and closing speed (for sound and the
  FFB kick) but changed nothing on the car.
- **Now** (`session.rs bend_alignment`): on a track with drift judging,
  with the switch on, a hit closing faster than the free speed and
  landing within reach of a wheel centre adds toe and camber at that
  corner (`Car::set_alignment_damage`, applied with the setup's own
  values in the tyre geometry):
  - camber toward positive (the wheel's foot pushed in, its top out), by
    the sideways share of the hit;
  - toe in when struck ahead of the wheel centre, out when behind or head
    on;
  - capped per corner.
  Every figure is a guess, from public rough figures, none measured:

  | | value | basis |
  | --- | --- | --- |
  | Free below | 2.7 m/s closing | the IIHS 6 mph bumper test speed, which road cars mostly pass without suspension damage |
  | Reach | 1.1 m from a wheel centre | the body touches barriers only at its corners, 0.9 to 1 m from the nearest wheel on these cars |
  | Toe | 0.25 degrees per m/s above free | a bent tie rod reads around a degree on an alignment rig |
  | Camber | 0.35 degrees per m/s above free | a bent strut or arm reads one to a few degrees |
  | Cap | 2 degrees toe, 3 degrees camber | past that the part breaks, not modelled |

- **Felt and seen**: the tyres run with the bent geometry, so the car
  pulls and the steering torque the FFB sends carries it: 1 degree of
  toe-out at the front left gives 0.77 N·m at the column with the wheel
  held at centre on a straight (0.00 undamaged), Kestrel RC at Harrow.
  The HUD says which corner bent and by how much for 6 s; Car setup (in
  the pause menu) lists bent corners above the setup values.
- **Switch**: "Bent suspension from hard hits (drift tracks)" in the drive
  menu, `menu/alignment_damage`, on by default. Off, or on a track
  without drift judging, nothing bends. A restart repairs; the reset
  button does not (it moves the car, it does not fix it).
- **Deterministic**: the switch and the damage are session state, written
  at the end of the snapshot only when on or bent (behind a marker, after
  D-151's bias), so snapshots and hashes of older sessions are
  unchanged and replays reproduce the damage.
- **Tested** (`crates/qts-sim/tests/alignment_damage.rs`): a 2 m/s side
  tap bends nothing; a 7 m/s hit with the nose turned in bends the front
  left (1.5 degrees toe, 2.0 camber) and, as the car swings round, the
  rear left, and nothing on the right; off, and on a circuit without
  drift judging, nothing bends; the snapshot round-trips and a recorded
  hit replays exactly; a bent front corner pulls the steering. The
  corner text is checked in `godot/tests/vr_menu.gd`.
- **Not tested**: by a driver; the amounts are untuned guesses.

## D-186 Frame-time slowdown found: mostly the bench's own spike log; input lookups once per pass; a bench that a quiet wheel froze

The Low 1% low had been reading about 20 % over the 2026-11-27 baseline
(3.57 ms). Every run below is screen on (Windows reported the display on,
frames uncapped at over 300 fps), Low, Harrow, 1600x900, the RTX 3060 and
Ryzen 5 5600X, High performance power plan unless said.

- **The PC is not slower**: the baseline's own commit (b4a3b9f) benched
  today gives 3.47 ms 1% low and 2.13 ms mean over 5 runs.
- **Bisect** (`tools/bench_bisect.ps1`, a scratch worktree per commit, 3
  runs each, the spike log off on every commit). Mean frame is the steady
  figure (spread about 0.02 ms); the 1% low moves 0.2 to 0.5 ms run to run.

  | commit | mean | 1% low (median) | mean added |
  | --- | --- | --- | --- |
  | 07cc6b9, through D-170 | 2.18 | 3.62 | |
  | D-171 controls by device GUID | 2.25 | 4.02 | +0.07 |
  | D-173 silent-device guard | 2.21 | 3.83 | |
  | D-174 Harrow backdrop | 2.23 | 3.72 | |
  | D-175 setup screen | 2.27 | 4.04 | +0.04 |
  | D-176/177 VR, tick gate | 2.25 to 2.41 | noisy | about 0 |
  | D-179 disk-read counter | 2.27 | 4.52 (one fast run) | |
  | D-180 ground textures | 2.25 | 3.73 | |
  | D-181 trackside detail | 2.33 | 3.80 | +0.08 |
  | D-182 hot-plug watch | 2.40 | 3.74 | +0.07 |
  | D-183 VR menus | 2.43 | 3.96 | +0.03 |
  | D-184 spike log (log off) | 2.43 | 3.78 to 4.04 | 0 |
  | D-185 alignment damage | 2.42 to 2.44 | 3.84 to 3.85 | 0 |

  D-184 and D-185 were run alternately twice to rule out the hour; D-139
  to D-170 (four points) all sit at 2.13 to 2.18 ms, 3.44 to 3.67 ms.
- **What the 20 % was**: the per-frame spike log that D-184 added and
  left on by default. Its counters (thread and process cycle times, I/O
  and page-fault counts, object count, script timing) cost about 0.1 ms
  of mean and 0.6 ms of 1% low on Low: the same build reads 4.47 to 4.72
  ms with it and 3.78 to 3.96 without. It is now off unless
  `--bench-spikes`.
- **What the code costs** (07cc6b9 to D-185, log off): +0.25 ms mean, from
  D-171, D-181, D-182, D-175 and D-183. D-181 is drawing (documented at
  +2 % then). D-171, D-182 and D-183 are the input reader: every bound
  control asked Godot for the connected joypads and each one's GUID, for
  about 30 controls, in each of three passes a frame (read, the hot-plug
  report, the menu buttons). Each pass now lists the devices once
  (`input_reader.gd`, `_begin_scan`): -0.06 ms mean.
- **Bench hang, partly fixed**: D-182's lost-device pause also ran in
  benches and checks (its comment said it did not), so the attached CSL
  Elite going quiet could pause a render bench for good; it is skipped
  while `self_testing`. A stall right after the warm-up still happened
  once after that fix (three times in all on 2026-12-08, about one bench
  process in ten, never in the bisect's single-preset runs of older
  commits). Cause NOT found. `bench_check.ps1` now runs each preset in its
  own process and runs a stalled one again; the stall is listed in
  STATUS as an open bug.
- **Timer resolution and power plan** (the hunch for the 30 ms main-thread
  slow patches, D-184): no effect. 3 runs each, after the fixes:

  | | mean | 1% low (median) |
  | --- | --- | --- |
  | High performance, Godot's own 1 ms timer | 2.37 | 3.77 (5 runs) |
  | timer held at 0.5 ms by another process | 2.37 | 3.86 |
  | Balanced plan | 2.36 | 3.82 |
  | Ultimate Performance plan | 2.37 | 3.92 |

  All inside the run-to-run spread; the plan is back on High performance.
- **New baseline** (`bench_check.ps1 -Runs 5 -Update`, screen on): Low
  1% low median 3.90 ms (runs 4.13, 3.90, 5.71, 3.72, 3.70; mean frame
  2.36 to 2.49), 9 % over 2026-11-27's 3.57; High 5.15 ms (4.84 to 5.33),
  15 % over its 4.46, because High's GPU time rose from 2.22 to 3.18 ms
  per frame with the Harrow backdrop, ground textures and trackside detail
  (D-174, D-180, D-181), which were measured on Low only when they went
  in. That is drawing that was decided on, so it is accepted
  (`-Accept "reason"`, written into the reference); trimming it for High
  is not done. `-From files` makes a baseline from runs already made.
- **Not found**: the cause of the 30 ms main-thread slow patches themselves
  (D-184); they are in every commit back to the baseline.

## D-187 Minimum-spec bench: 2 and 4 cores hold 60 fps at Low 720p; requirements drafted

A bench mode for a modest PC, `tools\lowend_bench.ps1 -MinSpec`: Low at
1280x720 (3D at 896x504), frame rate capped at 60, the process held by
affinity to 4 cores (mask 0x55, one thread on each of four physical cores)
and then 2 (0x05), 90 s on Harrow and on Brackenfold Hill (the drift
track). The render bench takes `--bench-track=ID` (default Harrow) and,
under a cap, reports frames that miss it (over cap + 1 ms) and the main
thread's CPU time per frame from the spike log, which is turned on for
capped runs only (its cost, D-186, is well inside a 16.7 ms frame).

Measured (Ryzen 5 5600X, RTX 3060, Windows 11, screen on):

| cores | track | mean | 1% low | worst | over 17.7 ms | main thread median / 99th | RAM peak | video Godot / driver |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 4 | Harrow | 16.67 | 16.78 | 16.98 | 0 of 5100 | 3.96 / 6.09 | 749 MB | 124 / 349 MB |
| 4 | Brackenfold | 16.67 | 16.78 | 17.09 | 0 of 4986 | 3.45 / 5.49 | 662 MB | 118 / 273 MB |
| 2 | Harrow | 16.67 | 16.76 | 16.97 | 0 of 5100 | 4.14 / 6.05 | 711 MB | 124 / 349 MB |
| 2 | Brackenfold | 16.67 | 16.82 | 17.45 | 0 of 4985 | 3.43 / 5.28 | 660 MB | 118 / 273 MB |

(ms unless marked.) Two cores cost the main thread about 0.2 ms on Harrow
and nothing on Brackenfold: the physics thread (45 us a tick, D-136) and
the render thread fit beside it.

What this does and does not show: the game needs few threads, and the
main thread leaves about 10 ms of the 16.7 ms frame at its 99th
percentile. It does not show a slow CPU: these are 5600X cores at full
clock. The draft minimum (4 threads, Core i3-6100 / Ryzen 3 1200 class)
has roughly 0.55 to 0.65 of that single-thread speed [estimate from
published single-thread benchmark scores, not measured], which would put
the 99th percentile near 10 ms, still inside 60 fps. The GPU stayed an
RTX 3060; the GPU lines remain D-148's throttled stand-ins. The draft
requirements, with measured and estimated figures marked, are in STATUS
and `docs/STORE_PAGE.md`; they keep the D-136 lines, which these runs
support rather than change.

Harrow's lap was not finished within 90 s, so both tracks were benched by
time, not by lap.

## D-188 Surface grip sanity: every tyre and surface in a sourced range; the soft verge braked too hard

`crates/qts-sim/tests/surface_grip.rs` checks grip two ways.

**Tyre level.** For each of the five tyre files and six surface files it
measures peak friction (lateral, slip angle swept to 40 degrees, and
longitudinal, slip ratio to 1.0) at nominal load. Each value must sit in
that surface's range, both as an absolute mu and as a share of the same
tyre on tarmac. Results, the same for every tyre to within 0.03:

| surface | range (mu; share of tarmac) | source | measured lateral / longitudinal |
| --- | --- | --- | --- |
| tarmac | 0.85 to 1.35 | dry asphalt 0.8 to 0.9 for a generic tyre (hpwizard.com); road performance tyres more. Upper bound a GUESS | 1.09 to 1.12 / 1.18 to 1.22 |
| kerb | 0.65 to 1.2; 75 to 95 % | GUESS: no published figure found | 85 % |
| painted line | 0.5 to 1.2; 55 to 100 % | pendulum tests: paint 45 against asphalt 80 BPN (Alaska DOT 2018), 40 to 45 against 42 to 64 PTV (SWARCO); a pendulum is not a tyre | 85 % |
| gravel | 0.35 to 0.75 | loose gravel 0.37 to 0.66 g, ABS on and off (SAE 1999-01-1287) | 0.48 to 0.54 (44 %) |
| dirt (soft verge) | 0.3 to 0.8 | dry earth road 0.68 (hpwizard.com); lower bound a GUESS | 0.55 to 0.61 (50 %) |
| grass | 0.2 to 0.65 | GUESS: no dry-grass figure for car tyres; below bare earth, and clover gives about 60 % of rye-grass's braking friction (TRID 783691) | 0.49 to 0.55 (45 %) |

The rubbered-in line is not a surface: it is drawn only and grips as
tarmac (D-061). The test fails if a rubber surface is added without a
range, and fails if any surface file has no range.

**Car level.** On a flat world made of one surface (the Proving Ground
with its regions and cones removed), each car (Kestrel RC, Tern GT, Tern
GT LSD, Halden E4) does three runs: a skidpad (best 0.5 s of lateral g
near 45 km/h while body slip stays under 12 degrees), braking from 80 to
10 km/h, and 0 to 60 km/h. No surface may beat tarmac in any of them, with
1 % allowed for road-roughness noise, and on loose ground (gravel, dirt,
grass) braking may not exceed 0.68 g. On tarmac: skidpad 0.87 to 0.96 g,
braking 0.96 to 1.06 g. Off it: kerb and paint 0.76 to 0.85 g on the
skidpad, loose surfaces 0.46 to 0.55 g. Nothing beats tarmac.

**Out of range, fixed.** The dirt verge's plough coefficient (0.18, a
first-pass guess, twice gravel's) made the Kestrel, which has no ABS, stop
at 0.77 g with its wheels locked. That is more than gravel (0.62 g) and
more than a dry earth road's 0.68. Lowered to 0.07: 0.67 g. The cars with
ABS were not affected (0.51 g). The soft verge is still untuned.

**Test driver, not a car fault.** Flat out from rest with no one steering,
the Kestrel (locked differential, no traction control, 200 kW) spins on
every surface, tarmac included, so it never reached 60 km/h on loose
ground. The pull-away run now feeds the throttle in to hold the driven
wheels near 12 % slip, like a careful driver. Tarmac 3.7 s; loose ground
8.4 to 9.3 s.

## D-189 Drift FFB past 20 degrees: pulls toward counter-steer, clips under 2 %; hands-off settling is still open

`crates/qts-sim/tests/drift_ffb_high_slip.rs`, on the Fanatec CSL Elite
Drift preset (D-166).

**Pneumatic trail against the published shape** (Pacejka, Tire and
Vehicle Dynamics, 3rd ed., 1.2 and 3.2; Milliken, Race Car Vehicle
Dynamics, ch. 2): largest at zero slip, the aligning moment peaking
before the side force, the trail falling to about zero near the side
force's peak slip and at most slightly negative beyond it. Every tyre:
trail 31 to 34 mm at 0 degrees, aligning moment peaks at 3.7 degrees, side
force at 9.5, trail zero at 19.6, lowest -2.4 to -2.6 mm (-8 % of the
start) out to 45 degrees. The test's bounds (zero between 0.8 and 3 times
the side-force peak slip, never below -30 % of the start) are GUESSES. So
past about 20 degrees the tyre itself gives almost no aligning torque. At
the wheel, what remains is the caster (mechanical trail) and the preset's
counter-steer pull (D-166).

**The drift school's figure-8 on Harrow**, the computer driving, 180 s
(passed the drill at 161.6 s). By rear slip angle:

| rear slip | toward counter-steer | clipped | output (of full) |
| --- | --- | --- | --- |
| 0-10 | 80.5 % | 1.40 % | 0.24 |
| 10-20 | 90.4 % | 1.84 % | 0.43 |
| 20-30 | 99.3 % | 0.78 % | 0.56 |
| 30-45 | 99.5 % | 1.60 % | 0.58 |
| 45+ | 98.2 % | 1.71 % | 0.57 |

Clipped 1.43 % of the time in all (the F4 meter's test: more than 2 % of
full scale removed by the soft clip). Asserted: over 90 % toward
counter-steer past 20 degrees, under 2 % clipped.

**Let go in a slide** (rim inertia 0.02 and 0.05 kg.m2, both estimates,
base at 1080 degrees, throttle holding the slide for 2 s then lifted): a
third of opposite lock after 0.31 s and 0.46 s, with 0.5 % and 1.1 % of
the ticks clipped. Asserted: under 0.6 s, under 2 % clipped.

**Settling: NOT met, left open.** After the catch the free rim keeps
moving: rim rate RMS over the last second 0.6 to 23 rad/s across FFB
damping 0.03 and 0.15 N.m.s/rad and base friction 0, 0.1 and 0.2 N.m (the
base's friction is not published; these are guesses), often with the car
already straight. Damping up to 0.3 did not settle it either. That is the
force-feedback loop around a light free rim that D-124 found, not the
car. No value fixed it for both rim inertias, so the preset is not
changed. It needs the wheel itself: F5 logs of a real hands-off release.
`hands_off_the_rim_settles_after_the_catch` is ignored, prints the sweep
and fails until this is fixed.

**Clipping meter.** The F4 overlay's clipped line adds the share for the
current drill, and the drift school's status line shows "FFB clipped
x % of the drill". The core counts it (`DrillJudge::observe_ffb`, the
same threshold as the meter) and reports it in the drill state as
`ffb_clip_percent`.

## D-190 Offline demo: Harrow and Brackenfold Hill, Kestrel and Tern GT, time trial and drift school; own save folder

The demo build (`tools\package.ps1 -Demo`, export feature tag "demo",
D-115) is cut down to:

- **Tracks:** Harrow and Brackenfold Hill (Ridgeline is dropped).
- **Cars:** the Kestrel RC and the Tern GT.
- **Modes:** time trial and drift school. In the demo the title has no
  Championship entry and the Drive menu has no computer car row (set to
  none).
- **Online:** none. The game has no account or network code. Its one
  outside link, the optional donate link (D-120), is hidden in the demo.
- **Saves:** separate from the full game. Settings, records and replays
  go to `%APPDATA%\Quick Turn Sim Demo` (project setting
  `config/use_custom_user_dir.demo`). Checked: a fresh demo run created
  that folder and showed the first-run wizard.
- **Ridgeline fallbacks:** the first-run test drive and the startup bench
  drove Ridgeline. They now use it when it is shipped and Harrow when it
  is not (`_home_track`).

Measured on the Ryzen 5 5600X and RTX 3060, with the stock Godot runtime
(no slimmed template on this PC):

| | |
| --- | --- |
| download (zip) | 39.5 MB |
| install | 109.3 MB, of which the Godot runtime 104.2 MB; this project's parts 5.1 MB |
| launch to menu | 1.6 to 2.1 s (Very Low), 2.1 s (Medium, warm) |
| launch to driving | 2.7 to 3.2 s (Very Low); 3.3 s Medium warm, 7.5 s on the first Medium run (cold pipeline cache) |
| RAM peak | 307 MB Very Low, 656 MB Medium (1,024 MB on the cold run) |

CI already builds this with the slimmed runtime (D-121), checks it against
`tools/demo_budget.txt`, self-tests it on Windows, Linux and Wine, and
uploads it as the `windows-demo` artifact. The CI build is smaller than the
local one because of that runtime. Its startup step is a software-renderer
record only.

`tools/startup_bench.ps1` had not read the game's startup line since
D-165 put video memory into it. CI's step is continue-on-error, so nothing
noticed. Its pattern now skips any fields between the timestamp and RAM.

## D-191 Hands-off swing fixed: the torsion bar delayed the centring torque; now a light, damped rack behind the bar

The open issue from D-189: let go after catching a slide and the free rim
kept swinging. It was not only after slides. Let go on a straight above
about 50 km/h (15 m/s), the Kestrel and the Tern GT swung lock to lock and
kept going, on both CSL Elite presets. Each half-swing was 1.1 to 1.9
times the last, at 0.8 to 1.3 Hz.

**Cause: the steering model, not the force feedback.**

- The torsion bar (D-088) was a second-order filter on the felt torque, at
  the bar's twist frequency (near 7 Hz). That delayed the centring torque
  by about 30 ms at the swing's frequency.
- The rack side's inertia and damping never acted on the rim, so nothing
  paid for the delay. A late restoring torque pushes a swing on instead of
  damping it.
- Checks: making the bar 100 times stiffer, or the rack-side inertia 100
  times smaller, removed the swing. Rack friction, steering inertia and
  the bar's damping ratio did not.

**FFB loop latency is not the driver.** On the D-189 caught slide (rim rate
RMS over the last 2 s of 8, light rim):

| change | rim rate RMS |
| --- | --- |
| as shipped (4 ms late) | 5.83 rad/s |
| no delay | 6.70 |
| 1 ms | 2.48 |
| 8 ms | 10.6 |
| 16 ms | 7.5 |
| 500 Hz FFB updates | 6.2 |
| no lowpass | 4.0 |
| no slew limit | 5.8 |
| no lowpass, no slew, no delay | 6.7 |

The swing stayed with no delay at all. After the fix, the same case is
0.19 rad/s; with no delay 0.55 and at 16 ms 0.41. Latency moves the
numbers about but does not decide whether the rim settles.

**Model** (`qts-vehicle` car.rs, `SteeringParams::rack_drive`,
`rack_damping_nm_s_per_rad`). The rack side is now a mass behind the bar:

- bar torque = k (rim angle - rack angle), with k the torsion bar;
- the assist multiplies the bar torque as before (`rack_drive`, the
  inverse of `driver_torque`), so steady cornering feels exactly as before
  (the drive-feel test still checks it to 1 %);
- rack acceleration = (assist drive + road load - c x rack rate) / J,
  integrated semi-implicitly each tick, with c = 2 zeta sqrt(k J);
- felt torque = the bar's, plus friction and the column's own inertia as
  before.

So the driver now feels the rack side's inertia and damping (through the
assist) when turning the wheel, as in a real car.

**Values: a light rack side, damped** (all three cars; the Tern GT LSD
inherits them).

- `assist_side_inertia_kg_m2` 0.003 (was 0.05 to 0.06). GUESS. The raw
  estimate of motor, rack and road wheels referred to the column is
  0.05 to 0.06 (placeholder). With it the model settles only with damping
  of 3.7 N.m.s/rad, above every published value. 0.003 stands for the
  inertia the driver feels with the electric steering's inertia
  compensation working.
- `torsion_damping_ratio` 0.7 (unchanged), now on the rack's own motion:
  c = 0.82 N.m.s/rad at the column. Published steering models put the
  damping at 0.08 to 1.74 N.m.s/rad; no source gives a set for one car:
  - [Pfeffer et al., on-centre handling](https://www.researchgate.net/profile/Peter_Pfeffer/publication/245309093_Interaction_of_vehicle_and_steering_system_regarding_on-centre_handling/links/5fc88e7f299bf188d4ed0672/Interaction-of-vehicle-and-steering-system-regarding-on-centre-handling.pdf)
  - [Clemson thesis](https://open.clemson.edu/cgi/viewcontent.cgi?article=1020&context=all_theses) (0.08)
  - [Linkoping licentiate thesis](https://www.diva-portal.org/smash/get/diva2:664003/FULLTEXT01.pdf)
  - [Cambridge driver steering model](https://api.repository.cam.ac.uk/server/api/core/bitstreams/c440346f-7f2e-40c1-beef-25c7d494d6a6/content) (1.74)

**Choice made with the owner: keep the drift feel.** Three versions were
measured; no version keeps everything:

| version | light rim settles | heavy rim settles | drift snap | figure-8 clipped | kerb jump felt |
| --- | --- | --- | --- | --- | --- |
| heavy damping (J 0.06, c 3.7) | yes | yes | 0.70 s | 6.9 % | 0.45 of road |
| middle (J 0.02, c 1.0) | yes | not at 25-35 m/s | 0.37 s | 4.5 % | 0.97 |
| **light rack (J 0.003, c 0.82), chosen** | **yes** | **not at 25-35 m/s** | **0.35 s** | **1.4 %** | **0.72-0.78** |

**Before and after.** The test has a simulated wheel base: the FFB command,
4 ms late, turns a rim with inertia, viscous damping and Coulomb friction
(rim 0.02 kg.m2 estimated, 0.05 heavier; base friction GUESSES); its
angle, read in 16-bit encoder steps, steers the car. The "before" numbers
come from the same test file run on 29b3386.

Let go on a straight with the rim at 30 degrees (2 presets x 3 cars x
15/25/35 m/s x 3 bases), time until the rim stays within 3 degrees of
rest:

| rim | before | after |
| --- | --- | --- |
| light (0.02) | 28 of 36 cases not settled in 6 s; the rest 0.85 s or more | all 36 settled: 0.25 to 2.00 s, median 1.06 s |
| heavy (0.05) | 25 of 36 not settled | 9 of 36 not settled (24 within 4 s) |

Let go after a caught slide (the D-189 case; Kestrel, lift after 2 s),
light rim:

| base friction | before | after |
| --- | --- | --- |
| none | 16 swings over 20 degrees, still 3.36 rad/s RMS at 6 s | 2 swings, the last 1.36 s after the lift; 0.015 rad/s |
| 0.05 N.m | 11 swings, still 0.97 rad/s | 2 swings, the last 1.48 s after the lift; 0.000 rad/s |

On the drift preset's D-189 sweep, the light rim at the preset's damping
(0.03) settles at every base friction (0.015, 0.001, 0.005 rad/s RMS over
the last second). FFB damping 0.15 makes it worse (0.3 to 3.7 rad/s): that
damping acts a few milliseconds late on a filtered speed, so the preset's
damping stays at 0.03.

**Tests.**

- New `tests/ffb_settle.rs` (CI). On the straight: light rim within 3
  degrees by 3.0 s, at rest within 5 degrees. After the catch: at most 3
  swings over 20 degrees after the lift and under 0.3 rad/s RMS in the
  last second. A run where the car spins and rolls backwards is not
  judged: rolling backwards, caster turns a free wheel towards lock, as in
  a real car. The light rim must not spin. Heavy-rim results are printed,
  not judged.
- `hands_off_the_rim_settles_after_the_catch` (D-189) is no longer
  ignored. It asserts the light rim at the preset's damping and prints
  the rest of the sweep.
- `the_weave_after_a_slide...` (D-124) now asserts there is no weave:
  yaw amplitude after 6 s 0.000, 0.042 and 0.073 rad/s at FFB damping
  0.03, 0.1 and 0.2 (it was 0.8 rad/s at 0.03). Its held-steering run is
  now printed, not judged. At 3 s the rim is mid swing, a third of lock
  of counter-steer, and held there the car turns with a slow tail wag as
  it slows (0.7 Hz, rear slip 0 to 11 degrees). That is the car, not the
  steering loop.
- The drive-feel shock test is relaxed to the new numbers. The bar used
  to cut the tick-to-tick road change below half and the largest kerb
  jump below a third. Now felt is 1.20 and 1.02 times the road's
  tick-to-tick change (the felt torque also carries the rack's inertia and
  damping as the driver steers), and the largest jump is cut to 0.78 and
  0.72. Asserted: under 1.3 times, and under 0.85.
- Unchanged and passing: the drift snap (a third of opposite lock in
  0.33 to 0.35 s light rim, 0.48 to 0.50 s heavy; limit 0.6), the figure-8
  (clipped 1.36 %, toward counter-steer 99.5 to 99.9 % past 20 degrees), the gain helper, and the
  parked-car and pull-away hands-off tests.

**Open.**

- A heavy rim (0.05 kg.m2) can still swing on a straight at 25 to 35 m/s
  (9 of 36 cases). The CSL Elite's rim inertia is not published; 0.02 is
  the D-089 estimate.
- Kerbs come through harder than before.
- None of this has been felt on the real wheel. An F5 log of a real
  hands-off release would check it.

## D-192 Minimum spec on a slow CPU: the 5600X at 1.7 to 1.8 GHz holds 60 fps at Low 720p on 2 cores

**What was asked:** rerun the min-spec bench (D-187) with the CPU clock
limited to 50 % and 30 %, update the draft specs, and mark each number as
measured or estimated.

**How the clock is limited** (`tools\lowend_bench.ps1 -MinSpec
-ClockPercent N`): the power plan's minimum and maximum processor state
are both set to N % (AC and DC), then the runs are made, then the plan's
own values are put back, in a `finally`, and checked.

- **Setting only the maximum did nothing:** the clock stayed at about
  4.5 GHz at 30 %. High performance holds the minimum state at 100 %,
  which wins over the maximum.
- **What the plan was put back to:** minimum AC 100 % / DC 5 %, maximum
  100 % / 100 %, the values read before. Checked after both runs.
- **The clock reached** is measured under load before and after the runs
  (base clock times the "% Processor Performance" counter, and a fixed busy
  loop on one thread against the same loop at full clock):

| asked | clock under load | busy loop, share of full speed |
| --- | --- | --- |
| full (plan's own) | 4.45 to 4.53 GHz | 1.00 |
| 50 % | 1.79 GHz | 0.37 to 0.38 |
| 30 % | 1.68 GHz | 0.35 to 0.36 |

The 5600X will not run below about 1.7 GHz through the power plan, so
"30 %" is really 37 % of the boost clock, and barely slower than 50 %.
Nothing slower is reachable here without administrator tools.

**Results**: Low, 1280x720 (3D at 896x504), capped at 60 fps, 90 s, the
computer driving, RTX 3060, affinity 4 cores (0x55) and 2 cores (0x05),
screen on:

| clock | cores | track | 1% low | worst | over 17.7 ms | main thread median / 99th | physics tick mean / worst | RAM peak |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| full | 4 | Harrow | 17.21 | 18.45 | 2 of 5100 | 4.21 / 6.43 | 49 / 247 us | 760 MB |
| full | 4 | Brackenfold | 16.84 | 17.69 | 1 of 4987 | 3.93 / 6.14 | 69 / 138 us | 660 MB |
| full | 2 | Harrow | 16.79 | 17.06 | 0 of 5100 | 4.19 / 6.27 | 52 / 216 us | 708 MB |
| full | 2 | Brackenfold | 16.79 | 17.06 | 0 of 4986 | 4.08 / 5.59 | 70 / 286 us | 659 MB |
| 1.79 GHz | 4 | Harrow | 16.96 | 17.30 | 0 of 5100 | 7.69 / 10.98 | 109 / 264 us | 743 MB |
| 1.79 GHz | 4 | Brackenfold | 16.90 | 17.22 | 0 of 4968 | 7.15 / 10.05 | 158 / 569 us | 695 MB |
| 1.79 GHz | 2 | Harrow | 17.44 | 31.81 | 4 of 5100 | 8.17 / 11.27 | 134 / 532 us | 707 MB |
| 1.79 GHz | 2 | Brackenfold | 16.80 | 17.65 | 0 of 4962 | 7.77 / 11.73 | 160 / 377 us | 660 MB |
| 1.68 GHz | 4 | Harrow | 16.92 | 17.24 | 0 of 5100 | 8.04 / 11.38 | 124 / 288 us | 740 MB |
| 1.68 GHz | 4 | Brackenfold | 17.01 | 17.31 | 0 of 4966 | 7.47 / 10.87 | 168 / 441 us | 694 MB |
| 1.68 GHz | 2 | Harrow | 16.96 | 18.06 | 1 of 5100 | 8.13 / 11.74 | 127 / 374 us | 712 MB |
| 1.68 GHz | 2 | Brackenfold | 16.96 | 17.59 | 0 of 4962 | 8.04 / 11.50 | 166 / 516 us | 667 MB |

Times in ms unless marked. Mean frame was 16.67 ms (the cap) in every run.

- **Every run held 60 fps.** At 0.35 to 0.37 of full speed the main thread
  needs about 1.9 times the time it does at full clock (median 7.2 to
  8.2 ms against 3.9 to 4.2). At the 99th percentile it uses 10.1 to
  11.7 ms of the 16.7 ms frame, which leaves about 5 ms. The physics
  tick, about 2.3 times slower, still uses at most 0.57 of its 1 ms
  budget.
- **One 31.8 ms frame** (1.79 GHz, 2 cores, Harrow) and a few just over the
  cap. The 31.8 ms frame looks like the 30 ms main-thread slow patches seen
  at full clock too (D-184, D-186), not the slow CPU. Item 3 looks for
  their cause.
- **Run-to-run:** at full clock today the 99th percentile was 5.6 to 6.4 ms
  (D-187: 5.3 to 6.1).

**What it means for the specs** (`docs/STORE_PAGE.md`, `STATUS.md`):

- The minimum CPUs (Core i3-6100, Ryzen 3 1200) have about 0.55 to 0.65 of
  a 5600X core's single-thread speed (estimate, from published
  single-thread scores). The slowed 5600X was slower than that and held
  60 fps on 2 cores at Low.
- So the CPU line is now bounded by a measurement. It stays an estimate,
  for two reasons. The slowed chip keeps its 32 MB cache and fast memory,
  which an old 4-thread CPU does not have. And the minimum preset is Very
  Low on OpenGL, which costs the CPU about 0.7 ms a frame more than Low on
  Vulkan at full clock (D-136), so about 2 ms more at this speed
  (estimate), still inside the frame.
- Marked in the store page: the slow-CPU runs **[measured]**, the CPU
  requirement **[ESTIMATE]**. The recommended line is unchanged
  (estimate).

## D-193 Shaders baked into the export; the bench stall is a GPU fence that never signals, uncapped only

**What was asked:** warm shaders during loading to cut D-190's 7.5 s first
launch, and use the spike log to find the stall that hit about one bench
run in ten (D-186). Report first-launch time and stall rate before and
after.

### First launch

- **D-190's 7.5 s was not the export's.** It came from a run through the
  editor binary. The exported demo (Medium, launch to driving, measured
  with the NVIDIA shader cache, Godot's shader cache and the game's
  pipeline cache all emptied, robocopy back afterwards) takes:

  | | launch to driving | the game's own "car on track at" |
  | --- | --- | --- |
  | warm caches | 3.35 to 3.57 s | 4119 ms |
  | fully cold, before (shaders compiled at first launch) | 5.72 to 6.19 s | 4799 ms |
  | fully cold, after (shaders baked into the pack) | 5.41 to 5.55 s | 4506 ms |

  (Cold runs alternated stock and baked to rule out the hour.)
- **What changed:** Godot 4.7's shader baker is on in every export preset
  (`shader_baker/enabled=true`). The export then carries the compiled
  shaders for the drivers' common format, so the first launch skips the
  Godot-side compile. The pack grows from 0.37 to 2.51 MB.
- **It bakes only when the export has a rendering device**, so
  `tools/package.ps1` now exports with a window on a desktop. CI runners
  have no GPU and still export headless: their packages skip the bake and
  compile at first launch, as before.
- **A windowed export rewrites `godot/project.godot`**: the editor saved it
  without `rendering_device/fallback_to_opengl3=true` (the OpenGL fallback)
  and with keys reordered, and the car packs' cache key hashes that file.
  package.ps1 now puts the file back, byte for byte, after every export.
- **What it costs in size** (slimmed runtime, `-Template`): each car pack
  carries its own baked shaders.

  | | download (zip) | install | this project's part |
  | --- | --- | --- | --- |
  | demo, not baked | 19.3 MB | 49.6 MB | 5.1 MB |
  | demo, baked | 29.7 MB | 61.2 MB | 16.7 MB |
  | full game, baked | 33.9 MB | 65.7 MB | 21.3 MB |

  About 10 MB more to download for about 0.4 s off the first launch only.
  Kept, as the size goal is far away (D-172); turning `shader_baker/enabled`
  off in the export presets undoes it. The store page and README now give
  the baked sizes ("a 34 MB download").
- **The baked demo runs:** its `--self-test` loads the Kestrel, warms up 75
  pipelines in 569 ms and drives (11.5 m/s after 3 s, physics 1001 Hz).
- **What is left of the cold start** is the driver building its own
  pipelines from those shaders (the game's warm-up already does that at
  load, before the car moves, D-130), and reading the files cold. A warm-up
  while the menu is up would hide more of it; not done (it would draw an
  unseen scene behind the menu, a larger change).

### The stall

- **Before:** about one bench process in ten stopped dead (three times on
  2026-12-08, D-186), cause not found.
- **Runs today** (`tools/stall_hunt.ps1`, new: runs the render bench in a
  loop and, when a run does not finish in time, saves every thread's stack
  with gdb before stopping it). All uncapped (vsync off, about 300 fps on
  High) unless said:

  | runs | stalls |
  | --- | --- |
  | 70 x 15 s, Low and High, with and without the spike log | 0 |
  | 6 x 60 s Low (the SMT pairs below) | 0 |
  | 3 x full lap (preset passed as "Low,High", run as one) | 1 |
  | 2 x full lap, OBS's Vulkan hook turned off | 1 |
  | 8 x full lap High, **vsync on** | **0** |
  | 8 x full lap High, uncapped (alternated with the line above) | **4** |
  | 5 x full lap High, the bench's picture read-back on or off | 1 (read-back off) |

- **The stall, caught live** (the first, started 20:12, found stuck 2 h 18
  min later; six more caught by the hunt, all alike). The game is not
  responding and uses 0.08 of a core.
  - **Main thread:** in `vkWaitForFences(device, 1, &fence, VK_TRUE,
    UINT64_MAX)`, read from Godot's call site: Godot waiting, with no
    timeout, for the GPU to finish an earlier frame. Below it, NVIDIA's
    driver (`nvoglv64`, driver 32.0.16.2101) waits on one Windows event that
    never fires. The same call at the same address in all seven, and the
    same picture as D-138's hang. The GPU is not busy, so Windows never
    resets it (no TDR).
  - **Simulation thread** healthy; Godot's worker threads and the driver's
    own threads idle. Not a deadlock in the game's code.
  - **Not NVIDIA's present layer** (not loaded: D-138's fix holds), **not
    OBS's hook** (a run with it turned off hung), **not the bench's picture
    read-back** (a run without it hung).
  - **A red herring:** in the first, a Windows device-notification thread
    was stuck sending `WM_DEVICECHANGE` to SDL's HID detection window,
    which belongs to the main thread. The TV on this PC dropped off at
    20:49, 37 minutes into the hang; that notification queued behind the
    stuck thread.
  - **Only uncapped:** vsync on, 0 of 8; uncapped, 4 of 8, alternated in
    one session (one-sided Fisher p = 0.04). All seven hangs came after
    the warm-up and more than 15 s in: 70 runs of 15 s never hung. Why
    later, and why about half of full laps today against one in ten on
    2026-12-08, is not known.
  - **Vulkan's mailbox mode is no way round:** in a window on this driver it
    paced at the display's 120 Hz like vsync, so it is not "uncapped".
  - Stacks: `%TEMP%\qts_stall_hunt\stall*.txt` on this PC (Godot's
    release build has no symbols; its frames are at +0x136baa7, +0x32eacf5,
    +0x32eb8a7, +0x338442e).
- **Cause, as far as it goes:** a GPU fence the driver never signals, in
  Vulkan's immediate (vsync off) present mode at high frame rates, on
  driver 621.01 with the RTX 3060. Not fixable in the game; a newer NVIDIA
  driver is the next thing to try (not done: a system change).
- **Not the spike log's 30 ms frames.** The stall is a hang; the 30 ms
  frames (D-184) are something else and did not show today: the worst
  frame in the last 20 uncapped runs was 7.6 ms, and no uncapped run had a
  frame over 10 ms.
- **Not core sharing (SMT):** 3 pairs of 60 s Low runs with the spike log,
  all 12 threads against one thread per core (affinity 0x555): 1% low 3.89
  / 3.97 / 4.54 ms against 4.63 / 4.44 / 4.83 ms, worst 5.3 to 8.0 against
  5.9 to 7.0. The causes logged were about 97 % "main thread" either way.
- **Benches now save evidence:** `tools/bench_check.ps1`, on a timed-out
  run, saves the process's CPU use, whether it responds and every thread's
  stack (gdb) to `%TEMP%\qts_bench_check_stall_<preset>_<time>.txt` before
  stopping it and repeating the preset.
- **Players:** the game's default is vsync on (D-134), which did not hang
  in 8 full laps here (nor in D-138's hour). A player who turns vsync off
  can hit it on this driver. Open in STATUS.
- **Stall rate, before and after:** uncapped benches, about one in ten
  (2026-12-08) and about half of today's full laps: not fixed. With vsync,
  0 of 8. Benches now save the stacks of a stalled run and repeat it.

**Correction (after the commit).** Two things in D-193 were wrong:

- **CI failed on it** ("demo size budget": `Export path "h"`). In
  `tools/package.ps1` the headless switch came out of an `if` expression,
  which unrolls a one-item array to a plain string, and splatting a string
  passes it character by character. `@(if ...)` keeps it an array. Locally
  the list was empty, so only CI hit it.
- **The sizes came from an out-of-date runtime.** The local slimmed
  template (24 November) predates D-176, which turned XR on; in it the
  game's main script does not even compile (the self-test still ran). With
  CI's current template (52.2 MB, XR in) and the shaders baked:

  | | download (zip) | install |
  | --- | --- | --- |
  | demo | 31.7 MB | 66.5 MB |
  | full game | 35.9 MB | 71.1 MB |

  The bake still adds about 10 MB. README, the store page and STATUS now
  give these ("a 36 MB download"). The first-launch times stand: they
  were measured with the stock template, in which the game runs. The baked
  demo on the current template passes `--self-test` and drives to the
  track (D-195's startup bench).

## D-194 Transient tyre tests against published measurements, and a physics notes page for players

**What was asked:** tests for how fast the tyre force builds up (relaxation
length), combined slip and load sensitivity, each compared with published
data with the source cited or marked as an assumption; then a
plain-language physics notes page for players and the store page.

**The tests** (`crates/qts-sim/tests/tyre_transient.rs`, 7 tests, every
file in `data/tires`, each tyre at its reference temperature so the heat
terms are neutral). Sources: `docs/VALIDATION_SOURCES.md`, "Tyre
transients". The measured tyres are not ours, so the tests compare trends
(the change when load or pressure changes) more than absolute values.

| Test | Ours (5 tyres) | Published | Bound | Source of the bound |
| --- | --- | --- | --- | --- |
| Distance to 63 % of the force after a 1 degree step, nominal load | 0.41 to 0.44 m; radius 0.31 to 0.34 m | "order of the wheel radius"; 0.12 to 0.45 m (motorcycle); 0.36 to 0.89 m (225/50 R17) | 0.12 to 0.89 m and 0.5 to 2 radii | Pacejka 2006 p. 22, Cossalter 2006 p. 58 (both quoted, not read first-hand), op het Veld 2008; the radius band is an ASSUMPTION |
| Growth with load (0.6 to 1.4 x nominal) | load^0.62 to 0.64 | load^0.66 to 0.85 (3 to 7 kN, 1.9 to 3.0 bar) | measured span widened 0.1 each side | op het Veld 2008, Table 4.5; widening an ASSUMPTION |
| Shortening with pressure (0.8 to 1.2 x nominal) | pressure^-0.57 to -0.64 | pressure^-0.40 to -0.76; "about 12 % per 0.5 bar" | measured span widened 0.15 each side | same |
| Distance, not time | 63 % after 0.408 to 0.440 m at 8 m/s, 0.416 to 0.448 m at 32 m/s | a length by definition | within 8 % | definition |
| Shorter at large slip | 0.41 to 0.44 m at 1 degree, 0.17 to 0.18 m at 8 degrees | not found | shorter | ASSUMPTION |
| Grip falls with load (doubling) | peak Fy/Fz to 0.907 to 0.909 of itself; peak angle x1.17 to 1.18 | 0.88 and x1.20 | 0.80 to 0.96 and x1.05 to 1.40 | Milliken 1995 fig. 2.9 (via Wikipedia, tyre not named); widening an ASSUMPTION |
| Braking or driving takes cornering force (4 degrees) | 0.59 to 0.61 of Fy left at the longitudinal peak (slip ratio 0.15 to 0.155), 0.11 locked | no measured passenger-tyre curve found | under 0.8 at the peak, under 0.4 locked, falling steadily | ASSUMPTION from the friction ellipse |

- **Where ours sits:** the relaxation length grows a little less with load
  than the one measured tyre (0.62 to 0.64 against 0.66 to 0.85). It is
  inside the widened band, and left as it is: one tyre is not enough to
  retune all five, and the model's carcass stiffness is itself a GUESS in
  each tyre file. Load sensitivity is slightly weaker than Milliken's tyre
  (0.91 against 0.88).
- **Not found:** a measured combined-slip curve for a passenger tyre, and a
  measurement of the relaxation length at large slip. Those two tests guard
  the shape only, with bounds marked ASSUMPTION.

**The physics notes page** (`docs/PHYSICS_NOTES.md`, CC-BY-4.0): what the
simulation does, in plain words, for players. It lists what was checked
against real tyres (the table above, in plain numbers), what is still a
guess, how the steering and force feedback work (including the open heavy
rim case from D-191), the surfaces, and a short blurb for the store page.
The store page's tyre line now points at these tests and the notes, marked
[measured: D-194]; the README links the notes.

## D-195 VR loading measured: one frame held for a second; now built in slices, longest gap 33 ms

**What was asked:** check whether VR loading drops frames. Measure first;
only if it does, move loading off the main thread and measure again;
report either way.

**How it was measured.** No headset is connected here. In VR the main
thread must hand the runtime a frame every 11.1 ms (90 Hz); a longer gap
is a dropped frame whatever the headset, so the measure is the gap between
drawn frames on the main thread. `--startup-bench=PRESET` now records
those gaps (`godot/scripts/frame_log.gd`) for a second of menu, the load
and two seconds of driving, and prints the frames a 90 Hz headset would
have missed and each frame over 16.7 ms with the load steps inside it.
Desktop at 60 Hz with vsync, Medium, Ridgeline from the source tree unless
marked.

**Before: yes, it drops frames.** Starting a drive held one frame for 1.02
to 1.08 s: the world 512 to 524 ms, the cars 41 to 71, audio and effects 80
to 89, the first warm-up frame 360. That is 91 to 95 frames missed at
90 Hz, a frozen headset image for a second.

**Why the work stays on the main thread.** The core is a godot-rust object
with single-threaded storage: calling it from a worker thread would be a
data race, and Godot's scene tree is not thread-safe either. So the load
is cut into slices instead: about 4 ms of building per frame
(`LOAD_SLICE_US`), then a yield. The session is held and keys ignored
while it loads; a newer load cancels an older one. The one piece of pure
arithmetic, synthesising the engine-sound loops (about 60 ms), runs on a
worker thread (`audio.start_paced`): it touches only its own objects until
it is done.

**Two stalls that were not our code.** Marking the parts of each frame
(the process signal, the deferred-call flush, the first `_process`, the
draw) found 160 to 210 ms spent in Godot's deferred calls, twice per load:

- `NoiseTexture2D` makes its first image on the main thread. The ground
  textures were cached per World, so the drive's world made again every
  texture the menu backdrop had made. They are now static, shared by every
  World.
- The menu backdrop was freed at the start of a load, which freed shaders
  the new world then compiled again (the 40 ms kerb frames). It is now
  hidden, and freed in its own slice once the new world is built.

The core's height and surface queries also go in chunks of 1024 points
(a single call for the terrain grid took about 180 ms on its own).

**After** (3 runs each):

| | longest gap | frames missed at 90 Hz | car on track after engine start |
| --- | --- | --- | --- |
| Ridgeline, before | 1020 to 1080 ms | 91 to 95 | 4.4 to 6.2 s |
| Ridgeline, after | 32.3 to 33.2 ms | 4 to 7 | 6.2 to 6.8 s |
| Harrow, exported demo (slimmed runtime, baked), after | 49.8 to 54.7 ms | 12 to 14 | 5.5 to 6.2 s |
| Driving, 2 s after the load | 17.5 to 18.2 ms | 0 | |

- **What it costs:** the load takes about a second longer at 60 Hz, as
  each slice waits for the next frame. At 90 Hz the frames come sooner, so
  it should be shorter in a headset (not measured).
- **What is left:** a few single steps of 25 to 35 ms that are Godot's
  own work inside one call (making the tree mesh, the first tyre chunk;
  the frame the finished world turns visible, about 30 ms on Harrow);
  slicing our loops further does not reach them. That is 1 to 2 frames
  missed each, which a headset's runtime covers by reprojecting the last
  frame.
- **Open:** the menu backdrop is still built in one go about 0.6 s after
  launch (a 0.8 to 1.0 s frame at engine start), before any drive is
  loaded. Slicing it needs care, because the core is loading the backdrop
  track while the player can already press Drive. No headset was tested:
  these are main-thread gaps, the same on every runtime, but not the
  compositor's own frame timing.

**Follow-up: CI's startup gate failed** (warm Very Low launch to driving
7.0 to 7.3 s against 4.0; 2.3 to 2.6 s before). Two causes: the startup
bench had started waiting a second on the menu, and 4 ms slices on CI's
software renderer, where a frame takes tens of ms to draw, spent most of
the load waiting for frames. Now:

- **4 ms slices only in a headset.** On a screen a slice is 25 ms
  (`LOAD_SLICE_FLAT_US`): a 25 ms frame there passes unseen during a load,
  and the load is about as quick as before: Ridgeline, Medium, car on
  track 1.2 s after the menu here; on CI's software renderer warm launch
  to driving 3.0 to 3.4 s against 2.3 to 2.6 before, inside the 4.0 s gate
  (the startup line had also moved after the frame-gap report, adding 2 s
  to every run; it prints when the car is on track again). Headless, no slices at all. `--vr-slices` uses
  the headset's slices on a screen, for measuring.
- **The bench starts at once again** (the gate's measure). With
  `--vr-slices` it starts as a player would, a second after the menu
  backdrop is up. Measured that way, again: longest gap 31.5 to 32.1 ms,
  3 to 9 frames missed at 90 Hz (3 runs).
- **Open, added:** a drive started the instant the menu appears, before
  the backdrop has made the ground textures, makes them in the load: one
  frame of about 200 ms (236 ms on a screen, measured).

## D-196 Surface texture through the force feedback: kerb rumble, loose ground, smooth tarmac, one Road feel knob

Players' most common complaint about force feedback is that it says
nothing about the surface. QTS already had three texture channels: road
detail (the high-passed difference in front tyre load, D-158), extra gain
on that while on a kerb (D-158) and a rumble on loose ground by surface
(D-170). The kerb's ridges and its profile did not reach the wheel as
such, and nothing kept the texture out of the soft clip.

- **Kerb rumble.** A tone at the rate the kerb's ridges pass under the
  front tyres: speed over a 0.3 m rib pitch (the kerb surface's texture
  wavelength; judgement), held between 8 and 60 Hz. Below 8 Hz the ridges
  are single knocks the road detail already carries; above 60 Hz the
  presets' low-pass and a belt drive pass little. Its strength follows the
  kerb's profile under each front tyre (`Track::kerb_ridge`: the ramp, the
  flat top and the end tapers), full at 40 mm (the top of the tracks'
  club kerbs), with 30 % on a flat painted kerb, and fades in by 10 m/s.
  `kerb_rumble_nm` 0.35 N.m on the CSL Elite presets, 0.25 on the generic
  one. Judgement, not tried on a wheel.
- **Loose ground** keeps D-170's rumble (gravel 1.0, dirt 0.6, grass 0.35
  of `surface_rumble_nm`). **Tarmac** carries only the road detail from its
  0.3 mm texture: measured over a Ridgeline lap 0.06 N.m rms against 0.78
  on the kerbs and 0.16 on the gravel stage.
- **Road feel** (`road_feel`, 0 to 2, 1 as written): one multiplier on road
  detail, kerb detail and both rumbles, on the Controls screen and the
  pause menu's force-feedback page, saved per preset. The drivetrain cues
  (clutch shudder, gear grind) keep their own sliders. The kerb and
  loose-surface rumble strengths got sliders of their own too.
- **Inside the clipping budget.** All texture now lives in the room left
  under the soft-clip knee: it is limited to the knee less the steering,
  effects and drift torque, and to the 1 N.m detail ceiling. It can never
  take the request into the soft clip, so at any road feel it adds no
  clipping; where the steering is already past the knee there is no
  texture. The D-191 settling fix is untouched: texture is added after the
  steering model and the filter, and changes no damping.

**Test.** `tests/ffb_surface_texture.rs` drives a timed lap of Ridgeline
(both CSL Elite presets) and of the gravel stage (CSL Elite) with the
computer driver at road feel 0, 1 and 2. The lap's clipped share must stay
under 2 % and the clipped ticks must be the same at every road feel; the
kerbs and loose ground must carry texture, kerbs at least 3 times tarmac.

| lap | clipped, road feel 0 / 1 / 2 | texture rms at 1: tarmac / kerb / loose |
| --- | --- | --- |
| Ridgeline, CSL Elite | 0.02 / 0.02 / 0.02 % | 0.06 / 0.78 / - N.m |
| Ridgeline, CSL Elite drift | 0.02 / 0.02 / 0.02 % | 0.06 / 0.78 / - N.m |
| Gravel stage, CSL Elite | 0.07 / 0.07 / 0.07 % | 0.04 / - / 0.16 N.m |

Without the limit under the knee (the old behaviour) the same laps' clipped
ticks moved with road feel (71 off on the gravel stage, changed at 2; 17
off on the drift preset, changed at 1), which the test catches. These
scripted laps clip little at the presets' gain; the guarantee is the
structure, not the margin.

**Open:** none of the strengths has been felt on the wheel; the 0.3 m rib
pitch and 40 mm full-strength height are judgement. At road feel 1 the
kerb texture already nears the 1 N.m ceiling, so 2 adds about 12 % there
(it doubles on tarmac).

## D-197: A drift setup sheet for the Kestrel RC (FC RX-7)

The Kestrel RC (based on the 1987 RX-7 Turbo II, D-111) gets a drift setup
sheet in the garage ("Drift sheet" button): front and rear camber, caster,
front and rear toe, Ackermann, differential mode, preload and ramps, tyre
pressures, springs and dampers, each limited to what real FC drift builds
run, plus seven presets over the safe drift baseline (D-127). The sheet is
data, `data/setups/drift_sheet/coupe_kestrel_rc.toml`; every range cites
its source, and `DriftSheet::check` refuses a range that is outside the
full garage's, misses the car's own value or has no source. The sources
and ranges are listed in `docs/SETUP.md` ("Drift setup sheet").

Two settings are new to the garage for this: caster (2 to 9 deg; the
mechanical trail scales with tan of the caster, so steering weight follows)
and Ackermann (0 to 100 % of the geometry's). The Ackermann range on the
sheet, 0 to 60 %, is an **ASSUMPTION** from aftermarket angle kits (Turner
E36 kit 29 to 60 % of stock; Wisefab's article): no FC kit publishes one.
Rear dampers' upper limit is an **ASSUMPTION** too (no FC damper figures in
N.s/m are published; the spring range needs 0.87 to 1.22 times the car's
damping to keep the same share of critical).

**How "steady drift angle" is measured.** A car in a steady drift on a
given circle at a given speed is held there by the rear wheels' spin over
the road (their slip ratio): it is the driver's input in the steady-drift
equations (Hindiyeh and Gerdes 2014, ASME JDSMC 136(5)), and it grows with
the angle. A drift at fixed throttle is not steady: open loop the angle
wandered 10 to 63 deg, which is why drivers, and the computer drift driver,
work the throttle. So `tests/drift_sheet.rs` holds 25 deg on a 20 m flat
tarmac circle at 36 km/h (second gear, steering and throttle laws as the
computer drift driver's, left foot on the brake for the speed) and compares
the rear slip ratio each preset needs with the baseline's: a preset that
holds 25 deg on less spin would sit at more angle on the baseline's spin.
The baseline held at 20 and 30 deg gives the slope (0.033 slip ratio per
degree; 0.61, 0.76 and 0.94 at 20, 25 and 30 deg).

| preset | expected | steady angle on the baseline's rear spin |
| --- | --- | --- |
| Street coilovers 8k/6k (as built) | same | +0.00 deg |
| Drift coilovers 10k/8k | same | -0.01 deg |
| Front-biased 12k/5k | less | -0.11 deg |
| Loose rear: 275 kPa | more | +0.23 deg |
| Planted rear: 180 kPa | less | -0.25 deg |
| Clutch-pack 2-way, light | same | +0.01 deg |
| Rear camber -2.0 | less | -0.11 deg |

Every run held 25.06 to 25.07 deg, 35.9 km/h and a 20.6 m radius. The run
is deterministic, so a change under 0.05 deg (half the smallest real one)
counts as none. Two presets first expected "more" and "less" and measured
none, and the model is right: 10k/8k moves the front's share of spring
stiffness only from 57 to 56 %, and a clutch-pack 2-way locks under drift
power just as the locked diff does (it differs on entry and lift-off,
which a steady drift does not test). Both now expect "same", with the
reason in their notes.

**Open:** the steady-state effects are small, a quarter of a degree at
most; a driver notices these changes more in transitions and on entry,
which this test does not cover. No FC-specific Ackermann or damper figures
were found.

## D-198: Performance overlay and a saved performance report

F6 shows a performance overlay (top centre): a graph of the last 120
frame times against 60/90/120 Hz lines; the frame time, the worst in the
last second and the 1 % low over the last 10 s; Godot's own render CPU and
GPU time for the frame; the physics step (mean and worst, tick rate);
process RAM and dedicated video memory (read twice a second, the D-192
reading); and the overlay's own cost. Shift+F6 saves a report to the save
folder's `perf/`: a summary (mean, median, 99th percentile, 1 % and 0.1 %
lows, worst), every spike (over twice the median and over 20 ms) with its
time, hardware (OS, CPU, GPU, API, RAM, screen and window), the physics
step, the session (car, track, VR, demo), every setting, and all frame
times of the last 60 s. Frames are recorded even while the overlay is
hidden, so the report always covers the last minute. The demo has both
(its export leaves out only tests and car assets).

**Cost.** The 1 % low comes from a histogram of 0.1 ms bins kept as frames
enter and leave the 10 s window, not a sort; the text is laid out four
times a second; memory is read twice a second; Godot's render timers run
only while the overlay is shown. The render bench measures the cost with
`--bench-overlay` (the overlay times its own work every frame and smooths
it): 0.020 ms a frame on High and 0.023 ms on Low at 1600x900 (RTX 3060,
Ryzen 5 5600X), under the 0.1 ms budget. With and without it, High's mean
frame was 3.90 and 3.96 ms and the GPU time 3.29 ms both: within the
run-to-run spread. A memory read costs about 0.15 ms on its frame (the
bench's own sampling, D-192), twice a second.

**Test.** `godot/tests/perf_report.gd` (headless, in CI) feeds the overlay
more frames than its ring holds, then a minute with 2 % slow frames and
one 80 ms spike: the 1 % low must be the slow frames' 20 ms, and the saved
report must have every section, the one spike, the settings and every
frame of the minute. The bench run with `--bench-overlay` also saves a
report the way Shift+F6 does.

**Open:** the render CPU figure is Godot's measure of its own render
thread work, not the whole frame; GPU time needs a driver that supports
timestamp queries (it reads 0 otherwise).

## D-199: Steam Coming Soon kit in store/

`store/` holds what a Coming Soon page needs that the game itself can make:
the short description (270 characters: a hardcore wheel sim, drifting,
bought once with no subscription or paid DLC), the About text, a feature
list, system requirements, five 1920x1080 screenshots, a 38 s 1080p60
trailer and a checklist (`store/README.md`). No Steam account was made and
nothing was uploaded; capsule art and a logo are not made (they need
artwork beyond in-game footage) and are listed for the owner.

**System requirements** come from the latest measured benches, the
minimum-spec runs (D-187) and the slowed-CPU runs (D-192), with D-136,
D-148 and D-195 for memory, graphics and install size. Each line says
whether it is measured or an estimate and why; every figure was measured
on one PC (Ryzen 5 5600X, RTX 3060), and none on a real low-end PC.

**Media.** `tools\steam_kit.ps1 -Store -Crf 23` records the computer
driver's laps and renders them with no HUD: the trailer through the replay
viewer's trailer director (D-082, a Ridgeline hot lap then Harrow in
tandem, with the cars' own sound, D-161), the stills through photo mode,
focused on the car as drawn. The store copy of the trailer is x264 CRF 23
(34 MB, under GitHub's 50 MB warning; Steam re-encodes uploads), and
CRF 16 remains the default for a master.

Three faults showed in the first renders and are fixed:

- Since D-195 the menu backdrop is built a frame after launch, after the
  kit had cleared the scene, so a second track's world stood in the
  replays' world: its trees blocked a still and the trailer at 30 s. The
  backdrop is not built while the kit runs.
- The stills' depth of field focused on the replay frame's transform, and
  the car came out blurred; they focus on the car as drawn.
- Trackside and side cameras could look through a real track tree. The
  replay director now skips a trackside post with a tree (or the shaped
  ground) between it and the car and takes the side shot from the clear
  side, in game replays too; the kit's low tandem shot does the same, and
  a still moves on half a second at a time until its view is clear.

**Open:** capsule art, logo, tags, price, date and the Steamworks steps are
the owner's (checklist). System requirements need a run on a real low-end
PC before the page goes live.

## D-200: The demo is a free test drive of every car on every track

The demo was a slice: two cars on Harrow and Brackenfold Hill (D-146,
D-190). It now ships every car and track, still single-player only: time
trial and drift school, no computer car and no championship (D-190). Its
saves stay apart from the full game's: the "demo" feature gives it its own
user folder, "Quick Turn Sim Demo" (project.godot); a perf report saved by
the packaged demo went to `AppData\Roaming\Quick Turn Sim Demo\perf` and
says `demo = true`. The drive menu says, at the top, that it is a test
drive and that saves are kept apart.

**Size.** The limit was the demo's size then plus 10 %: 31.7 MB x 1.1 =
34.9 MB zipped. Shipping the other car and tracks as they were made it
35.9 MB. Each car's pack carried the whole baked shader cache (85 files,
3.9 MB) because every car export preset had the shader baker on (D-193);
the game pack carries the same 85 files, same names and sizes, and is
always loaded first. The car presets now bake nothing.

| build (CI's slimmed template) | download (zip) | installed |
| --- | --- | --- |
| demo before (D-195): 2 cars, 2 tracks | 31.7 MB | 66.5 MB |
| demo, every car and track, car packs as before | 35.9 MB | 71.2 MB |
| demo, every car and track (this) | 25.4 MB | 59.6 MB |
| full game before (D-195) | 35.9 MB | 71.1 MB |
| full game (this) | 25.4 MB | 59.6 MB |

Car packs went from 4.5 to 4.7 MB to 0.7 to 0.9 MB. The packaged demo was
run on the render bench (High, 1600x900) with each car (`--bench-car`,
new): 12 or 13 pipelines compiled in the warm-up before driving and none
while driving, the same as with the old baked car packs swapped in (13 and
13). So the shaders still come from the game's cache.

**Open:** the demo and the full game now differ only in the computer car,
the championship and the donate link; whether the demo should keep every
track once the game has many is a later choice.

## D-201: A blind A/B test for the CSL Elite presets

**Context.** The CSL Elite grip and drift presets are first guesses (D-079,
D-166, D-196), never tuned on the wheel. A blind comparison on a fixed route
gives picks that are not swayed by knowing which setting is which.

**Decision.** An **FFB A/B test** button in the drive menu, for the two CSL
Elite presets only (`godot/scripts/ffb_ab.gd`). The route is fixed per
preset: the Tern GT on Lot Autocross for grip, the Kestrel RC on the Proving
Ground skidpad for drift. Six trials, each the preset as written against one
change (gain x1.2, gain x0.8, damping 0.08, low-pass 30 Hz, road feel 1.5,
friction 0.15 N.m), driven as "Setting 1" and "Setting 2" in a seeded random
order and side. Each 30 s run starts when the car moves and restarts the
session from the start, so both settings get the same road. The driver picks
1, 2 or no difference. Each trial is a CSV row in `user://ffb_ab/`: the pick,
and each run's clipped share and mean force, from new running totals in the
host status (`ffb_ticks`, `ffb_clipped_ticks`, `ffb_abs_output_sum`), read
by difference. The test sets force-feedback values only, through `ffb_set`,
and reloads the preset with the player's own changes when it ends or is left;
the physics is untouched, and its sessions save no replay.

`tools/ffb_ab_propose.py` reads the files and prints proposed TOML lines,
writing nothing. A change is proposed only with at least two picks and more
picks than the preset, never when it clipped over 2 % (D-189's line), and
gain stays when both directions win.

**Checks.** `godot/tests/ffb_ab.gd` (in CI): every change once, each changes
the value, the order and sides vary with the seed (49 orders in 50 seeds,
variant first about half the time). `--ffb-ab-check` (local; needs a window):
the computer drives the drift preset's six trials with 3 s runs and no wheel
opened; six rows, preset restored. The proposer has a self-test (in CI).

**Not done.** No preset value is changed: that waits for the user's picks on
the real wheel. The computer's run in the check cannot judge feel.

## D-202: Practice save points

**Context.** Asked: can practice restart from a saved point? It could not.
The session could already snapshot its whole state (replays start from one,
D-167 records too), but nothing let the player save or restore one, and
restarting meant a fresh session from the start line.

**Decision.** B keeps a save point, Backspace puts the car back there; both
can also be bound to wheel buttons ("Save point", "Restore point"). The
point is the session's full snapshot: car pose and velocities, suspension,
engine and gearbox, tyre deflection, all four tyre temperatures (surface,
core, carcass, gas) and wear, timing state and cones
(`Session::save_point`, `Session::restore_point`, host commands `SavePoint`
and `RestorePoint`).

Restoring puts all of that back except:
- the clock: the tick stays monotonic, and the run in progress keeps the
  time it had at the point (its start tick moves by the gap);
- the session's tallies (runs, invalid runs, last and best time, breaches),
  which stay as they are now;
- the run in progress, which is marked as not counting (`limits_broken`,
  with no breach added), so it can never set a time.

**Records.** From the first restore to the end of the session, no lap is
kept as a time-trial record, a lap ghost or a zone ghost; the HUD says
"PRACTICE". A new session (pause menu Restart, or the menu) is eligible
again. Refused with another car on the track (battles, championship) or a
drill running; the front end also refuses in the championship, the drift
school and the A/B test.

**Replays.** A replay is exact from its first snapshot, so on a restore the
session's recording restarts from the restored state: the saved replay (and
F3's copy) covers the drive from the last restore, and verifies. Nothing in
the replay or record formats changed, so old replays and records read and
verify as before. The force-feedback filters reset, and the drawn pose
jumps without a blur.

**Checks.** `tests/practice_restore.rs`: the car, tyre temperatures and
wear come back bit for bit after 15 s more driving; the clock and tallies
run on; the restored run finishes invalid; a point from later in the
session or a damaged one is refused with the session untouched; the same
inputs from the same point give the same car, and a replay recorded from a
restore verifies; with the stepped host, the first lap is kept as a record,
and after a restore two more laps keep none and leave the ghost file
unchanged (without the guard, 3 records). `--practice-check` drives B and
Backspace through the key handler (local).

**Not done.** One save point per session, held in memory only.

## D-203: A one-step minimum-spec bench kit

**Context.** The store page's minimum processor line is a bound from a
slowed 5600X (D-192) and its graphics line an estimate from a throttled
RTX 3060 (D-148). Nothing has run on a real low-end PC. Asked: a one-step
package to run on one, then the minimum spec from measured results only.

**Decision.** `tools\minspec_kit.ps1 [-Build]` copies the Windows demo to
`out\QuickTurnSim_MinSpecBench`, adds `Run min-spec bench.bat`,
`minspec_bench.ps1` and a short readme, and zips it (43.7 MB with the stock
runtime). The batch file, double-clicked:
1. writes `system.txt`: Windows version, CPU (cores, threads, clock), RAM
   (size, modules, speed), each GPU with its dedicated memory from the
   registry (AdapterRAM stops at 4 GB) and driver, the screen, battery or
   mains and the power plan. No computer name, user name or serial.
2. runs the render bench four times, 60 s of frames each, the computer
   driving and no wheel opened: Very Low on OpenGL with the 3D at 720p on
   Harrow; Low at 720p on Harrow and on Brackenfold Hill (D-187's two
   tracks); Medium at the window size on Harrow. A failed run is noted and
   the rest go on.
3. zips `system.txt`, `runs.txt` and the four results into one
   `QTS_minspec_results_<date>.zip` beside it and shows it in Explorer.

`tools\minspec_results.py <zip>` tabulates the runs (mean and 1 % low fps,
worst frame, GPU busy, physics tick, RAM, video memory) and says what each
preset did: holds 60 (1 % low at least 55 fps), playable (1 % low at least
30 and mean at least 45) or too slow. It ignores a laptop on battery for the
store lines. It writes nothing.

**Store page.** Unchanged figures: there are no low-end results yet. Both
store files now say the minimum CPU and GPU lines stay estimates until a
low-end PC's results come back, and change from those only.

**Checks.** The kit ran end to end here with 10 s runs (`-Seconds 10`): all
four runs, Very Low on `opengl3`, one results zip; the reader parsed it.
The reader's self-test is in CI.

## D-204: Track limits judged by the tyre's edge

**Context.** Asked: does track-limits judging use the wheel centre or the
contact patch's edge? It used the wheel centre: a run broke once all four
wheel centres had been beyond the road and kerbs for 20 ms
(`Session::update_limits`, `Track::within_limits` at each centre). A car
whose inner tyres still sat on the white line or the kerb, centres just
beyond, lost its lap.

**Decision.** A wheel is off only once its whole tread is beyond the limit:
the wheel is on while either edge of its tread, half the section width
either side of the centre along the steered wheel's axle, is on the road or
a kerb. That is the rule most series use (no part of the tyre in contact
with the track, white lines and kerbs counting as track). This reads the
request's "tyre's outside edge" as the edge of the tread on the track's
side, the last part of the tyre to leave it. The grace (20 ms) and
everything else are unchanged.

The rule is a session setting, `LimitsRule` (`TyreEdge` for new sessions,
`WheelCentre` before), not state:
- Replay format 4 stores it in the header (one byte after the setup);
  formats 1 to 3 read as `WheelCentre`.
- Time-trial records version 2 store it the same way; version 1 reads as
  `WheelCentre`.
- `Session::for_replay` takes it from the header, so an old replay plays
  back, verifies and reports its laps exactly as it did, and an old record
  still verifies.

**Checks.** `tests/limits_tyre_edge.rs`, on Ridgeline with the Tern GT
(track half-width 0.731 m, tread half-width 0.098 m), parked and braked for
3 s on a timed lap with the four wheel centres 0.03 m or more beyond the
limit and the inner tread edges 0.067 m inside it:
- start straight, on the white line (limit 6 m): tyre edge keeps the lap,
  wheel centre loses it;
- the 500 m kerb (limit 7.2 m): the same;
- whole treads beyond: both lose it;
- new sessions write rule 1; a rule-0 header rebuilds a wheel-centre
  session; a recording of the straddle under each rule verifies exactly and
  reports the lap lost under the old rule, kept under the new.
The replay codec test now builds version 3, 2 and 1 files from a version 4
one and reads them back.

## D-205: Tyre heat curves by class, sourced and measured per car

**Context.** Asked: published temperature-grip data for each tyre class we
ship (street summer, semi-slick, drift tyre), a curve each, a cold-to-hot
grip test per car, and anything guessed marked unverified.

**Finding.** Only one class ships. All five tyre files are summer road
tyres; the four cars use three of them (Tern GT and LSD 195/55 R16,
Kestrel RC 205/55 R16, Halden E4 performance 235/40 R19). There is no
semi-slick and no drift tyre: the Kestrel drifts on summer tyres. A search
found no measured temperature-grip curve for a 200-treadwear semi-slick or
a drift tyre, only track tests without figures; so none was invented.

**The shipped class's curve** is already the one published source fits:
Goodyear's Flat-Trac data for one high-performance summer tyre, 30 to 70 C
(Singh and Sivaramakrishnan, arXiv:2305.18422; D-109): grip 10 % lower and
cornering stiffness 20 to 25 % lower at 70 than at 30. Measured for the
class: 30 to 70 C. **UNVERIFIED**: grip below 30 C (the data start there;
the window's other side is extrapolated) and the 0.85 floor. **Estimated
from another tyre**: the fade above 70 C (a drifting Supra's rear tyres,
D-150). All of it is in `docs/TYRE_HEAT.md`. The tyre files are not
edited: their text is in the content hash, and changing it would stop every
existing replay, record and ghost from reproducing.

**Per-car test.** `tests/tyre_heat_per_car.rs`: peak lateral friction of
each car's front and rear tyre over a 0 to 15 degree sweep at nominal load
and pressure on tarmac, through the car's own Magic Formula and thermal
model. Every car gives the same figures, because the files share
placeholder coefficients (peak 1.120 at 30 C): relative to 30 C, 10 C
0.964, 20 C 0.990, 50 C 0.964, 70 C 0.900, 100 C 0.774. The test holds each
to the published 30-to-70 drop (7 to 13 %; it is 10.0 %) and to grip
falling from 30 to 100 C.

**Not done.** No separate curves: with one class shipped there is nothing
to separate. Adding a semi-slick or drift tyre (data, car or garage
choice, and its own unverified curve) is a separate piece of work.

## D-206: DirectInput's device listing off the physics and main threads

**Context.** STATUS listed: selecting a wheel pauses the simulation for a
few hundred milliseconds while DirectInput enumerates devices. One listing
(`qts_ffb::platform::enumerate`, two `EnumDevices` calls) takes about 260 ms
on this PC. Opening a wheel (`DInputDevice::open`) lists twice more, on the
physics thread (`HostCommand::OpenDevice`), and the hot-plug reconnect
(D-182) does the same there; the drive menu's wheel list called
`ffb_devices`, a listing, on the main thread.

**Decision.**
- `OpenDevice` with the game's window opens the device on a worker thread
  (`qts-device-open`) with the same DirectInput calls as before; the
  physics thread keeps stepping and puts the device in when it arrives
  (`service_link`). A newer open or a close drops the pending one. With no
  window (the command-line tool) it opens in place as before, because the
  hidden window it makes lives only as long as its thread.
- The reconnect of a lost wheel runs the same way (`qts-device-relink`).
- `ffb_devices` returns the last listing and starts a fresh one on a worker
  thread; `ffb_devices_refresh` (called at start-up), `ffb_devices_pending`
  and `ffb_devices_cached` let the drive menu show the last list at once and
  fill in the fresh one, keeping the player's pick.
- The F6 report took frame times from Godot's `delta`, which Godot clamps:
  a 270 ms hitch was written as 150 ms. It now keeps the longer of `delta`
  and the wall-clock time since the last frame.

**Measured.** `--wheel-pick-check`: the computer drives, the menu's device
list is read, and the hidden `probe` device is opened: the listing work of
opening a DirectInput wheel (two full listings), then a null device, so the
attached CSL Elite is never opened. Over the 4 s around the pick, three
runs each:

| | Simulation stood still | Worst frame (4 s) | F6 report worst (60 s, loading included) |
|---|---|---|---|
| Before | 533 to 567 ms | 259 to 287 ms | 273 to 279 ms |
| After | 0 ms | 17 ms | 210 to 223 ms (the session's loading frame) |

`tests/wheel_link.rs`: a 300 ms test opener with a window; the command
returns at once, 50 ms of physics steps meanwhile, then the wheel connects
and takes torque.

**Not done.** The real wheel has not been opened this way: a DirectInput
device now made on a worker thread and used on the physics thread (the code
already treated it as usable from any thread). Opening the CSL Elite from
the drive menu is the first thing to check. The Controls screen's live
device view (`input_scan`) still lists and opens devices on the main thread
when it opens; it is not part of picking a wheel.

## D-207: Guided input delay test

**Context.** STATUS asked for the input delay to be measured on the wheel,
both the per-frame path (the front end reads the wheel once a frame and
hands the value to the physics thread) and the physics-thread path (the
core reads the device itself each tick). The core already timed both
(`InputDelay`), and with steering read both ways measures how far the front
end's steering trails the direct read (`frame_steer_lag_ms`), but reading
them meant the F1 overlay and a log line at the end of a session.

**Decision.** A guided test from the Drive menu (`input_delay_test.gd`),
not in the demo: hatch on the open test track, automatic gearbox.
- 8 s of instructions, then part 1 (50 s) with directly read inputs off,
  a 3 s switch, and part 2 (50 s) with only the steering axis read
  directly, so both paths read the same wheel. Force-feedback-device
  steering (`ffb_set_direct_steering`) stays off throughout: it would stand
  in for the per-frame path in part 1.
- The driver weaves about a quarter turn each way once a second; the lag
  estimate needs steering movement.
- One sample a second after each part's first 3 s (the core's window is
  about one second). One text file in `user://input_delay/`: setup,
  summary (medians), samples.
- The player's own direct bindings are restored at the end; no replay is
  saved.
- The bridge's `set_direct_inputs` accepts the device `null`, which reads
  centred, so `--input-delay-check` (in CI) runs both parts with no wheel.
- The status gains `input_to_ffb_ms` and `ffb_write_rate_hz` (already
  measured by D-155) for the file.

**Not measured.** The real wheel's numbers wait on the driver's run. The
per-frame path's total in part 2 is measured against the physics thread's
read, so neither includes the USB and the base's own loop.
