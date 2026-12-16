<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# Physics notes

How Quick Turn Sim works out what your car does, in plain language: what
is modelled, what has been checked against real measurements, and what is
still a guess. We would rather you know where the model is weak than take
it on trust.

The cars and tracks are fictional. Their numbers are chosen to behave like
real cars of their kind. Each number in the game's data files says where
it came from and how sure we are of it: **measured**, **estimated** or
**placeholder**.

## The simulation

- **1000 steps a second, on its own thread.** The car is worked out 1000
  times a second, whatever your frame rate. A slow frame on screen does not
  change the physics.
- **Exact replays.** A replay is not a recording of where the car was. It
  is your inputs played back through the same physics, and it lands on
  exactly the same result every time. The game checks this.
- **Everything physical runs in one place.** The graphics only draw what
  the simulation says. Physics never depends on your graphics settings.

## Tyres

The tyre is where most of the feel comes from. Each tyre is modelled in
three layers.

1. **How much grip at a given amount of slip.** A tyre grips by being
   twisted slightly against the road: it points one way and travels a
   little another way (slip angle), or turns slightly faster or slower
   than the road passes under it (slip ratio). The force for a given slip
   comes from the Magic Formula. That is the standard way the tyre industry
   describes measured tyre curves (Pacejka, *Tyre and Vehicle Dynamics*).
   Grip rises with slip to a peak, then falls away as the tyre slides.
2. **How quickly the force arrives.** A real tyre does not produce its
   cornering force the instant you turn the wheel. The rubber and carcass
   have to wind up first, and that takes a short distance of rolling. In
   the game it takes about 0.4 m, roughly one wheel radius. This is why a
   quick flick feels different from a slow turn-in, and why the car settles
   rather than snapping.
3. **Heat, pressure and wear.** Each tyre has a tread surface, the rubber
   under it, the carcass and the air inside, each with its own temperature.
   Sliding heats the surface. Heat soaks into the carcass and raises the
   pressure. Pressure and temperature change the grip and stiffness. Worn
   tread grips less.

### What has been checked against real tyres

These are automatic tests that run on every change to the game. Each one
compares the model with a published measurement or rule. The tyres
measured were real passenger tyres, not ours. So we check that the
**trends** match: how much something changes when load or pressure
changes. Trends carry over from one tyre to another much better than
exact values do.

| What | Published | Quick Turn Sim |
| --- | --- | --- |
| Distance to build 63 % of cornering force, at normal load | about one wheel radius (Pacejka); 0.12 to 0.89 m measured | 0.41 to 0.44 m (radius 0.31 to 0.34 m) |
| How that distance grows with load | load to a power of 0.66 to 0.85, measured on a 225/50 R17 tyre (op het Veld, TU Eindhoven, 2008) | power of 0.62 to 0.64: a little less than measured |
| How it shortens with pressure | about 12 % per 0.5 bar, shorter when harder (same thesis) | 10 to 11 % per 0.5 bar |
| Grip per kg of load when the load doubles | falls to 0.88 of itself (Milliken, *Race Car Vehicle Dynamics*) | falls to 0.91 of itself |
| Slip angle of peak grip | 6 to 10 degrees on road tyres, rising with load (Milliken) | 8.8 to 10.6 degrees, rising with load |
| Braking or accelerating while cornering | takes cornering grip away, inside the friction ellipse (Milliken) | at peak braking 59 to 61 % of the cornering force is left; with the wheel locked, 11 % |
| Grip and stiffness when cold or hot | a summer tyre loses about 10 % of peak grip and 20 to 25 % of stiffness from 30 to 70 °C (Goodyear, Singh and Sivaramakrishnan, 2023) | cornering stiffness falls about 23 % over the same range |

### What is still a guess

- **The tyres themselves.** Most tyre numbers are scaled from one
  placeholder set. They are marked "placeholder" in the data files. No
  real tyre was measured for the game.
- **Build-up distance at speed.** On real tyres it grows a little with
  speed. In the game it stays the same.
- **Build-up at large slip.** The force arrives sooner when the tyre is
  near its limit (0.17 m instead of 0.41 m at 8 degrees). The direction is
  right, but we found no measurement to check the amount against.
- **Combined slip.** There is no published braking-while-cornering curve
  for a road tyre to compare with. The test checks only that the force
  stays inside the friction ellipse and falls steadily.

## Steering and force feedback

- **The force you feel comes from the tyres.** The front tyres try to
  straighten themselves. The game passes that torque up through the
  steering rack, the power steering and a torsion bar to your wheel. When
  the front tyres pass their peak, the steering goes light, as in a real
  car. That lightness is your warning that the front is sliding.
- **The steering column has its own inertia, spring and damping.** The
  rack has mass (lighter than a real rack, standing in for the inertia
  compensation that electric power steering does), and the torsion bar is
  a spring with damping. A wheel you let go of after
  catching a slide settles within about 2 seconds instead of swinging, in
  simulated tests with a rim about as heavy as an entry-level belt-driven
  wheel's (that weight is our estimate). A heavier rim at high speed can
  still swing; this is known and being worked on.
- **Clipping is shown, not hidden.** When the force asks for more than your
  wheel can give, it is clipped. A meter shows how often that happens,
  and one key sets the gain.
- **You feel the surface.** Kerbs buzz at the rate their ridges pass
  under the tyres, so faster as you go faster, and harder the higher up the
  kerb you ride. Gravel, dirt and grass rattle; tarmac is smooth apart from
  its fine grain. One Road feel slider turns all of it up or down. It only
  uses the force your wheel has left before clipping, so turning it up
  never makes the wheel clip more. The strengths are our judgement and
  have not yet been tuned on a real wheel.

## Grip on other surfaces

Tarmac, kerbs, painted lines, grass, gravel and dirt each have their own
grip and rolling resistance. Grass, gravel and dirt also let the tyre dig in
and plough.

## Where to read more

- `DECISIONS.md` in the source tree records every modelling decision,
  with the measurements behind it.
- `docs/VALIDATION_SOURCES.md` lists the real cars and published figures
  the cars are compared with.
- In the game, F11 shows each tyre's live grip curve with the point each
  wheel is working at.

## For the store page

> **Tyres you can check.** The tyre model is the industry-standard Magic
> Formula, with heat, pressure, wear and a carcass that winds up before it
> grips. Automatic tests compare it with published tyre measurements on
> every build, and our physics notes list what matches and what is still
> a guess.
