# Force-feedback A/B test (D-201)

A short blind test for the CSL Elite presets. It changes force-feedback
settings only, never the physics, and puts the preset back when it ends.

## Running it

1. Drive menu: pick **Fanatec CSL Elite** (grip) or **Fanatec CSL Elite
   drift**, and your wheel. The **FFB A/B test** button shows for those two
   presets (not in the demo).
2. The route is fixed per preset:
   - grip: the Tern GT on Lot Autocross, the cone course from the start;
   - drift: the Kestrel RC on the Proving Ground skidpad, steady donuts.
3. Six trials. Each is two 30 s runs, "Setting 1" then "Setting 2", from the
   start each time; the run starts when the car moves. One of the two is the
   preset as written, the other has one change. Which is which, and the
   order of the trials, are random.
4. After each pair, pick: **1**, **2** or **0** (no difference), by button
   or key. About 8 minutes in all.
5. The last screen names the file, in `ffb_ab\` in the save folder
   (`%APPDATA%\Quick Turn Sim\ffb_ab\` for the game,
   `%APPDATA%\Godot\app_userdata\sim-frontend\ffb_ab\` from the editor).

## The six changes

| Parameter | Change | What it should feel like |
|---|---|---|
| gain | x1.2 | stronger overall |
| gain | x0.8 | lighter overall |
| damping_nm_s_per_rad | 0.08 | more damped, calmer on the straight |
| lowpass_cutoff_hz | 30 Hz | smoother, less sharp detail |
| road_feel | 1.5 | more road and kerb texture |
| friction_nm | 0.15 N.m | a little friction, heavier at the centre |

Each row of the file has the pick and each setting's clipped share (the
share of 1 kHz force ticks over the soft-clip line, as the F4 meter counts
it) and mean force over its run.

## Proposing values

    py tools\ffb_ab_propose.py <file.csv> [more files]

prints proposed TOML lines; it writes nothing. A change is proposed only
when it was picked over the preset at least twice and more often than not,
and never when it clipped more than 2 % of its run. If gain up and gain down
both win, the preset's gain stays. Run the test on two or more days and pass
all the files.
