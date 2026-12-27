# Input delay test (D-207)

About two minutes on your own wheel. It times both ways your steering
reaches the physics and writes one file to send back.

## Before you start (once)

Part 2 reads the wheel's steering directly on the physics thread, so
steering must be bound that way:

1. Main menu, **Controls**.
2. Tick **Read wheel, pedals and shifter on the physics thread
   (recommended)**.
3. Bind **Steer** by turning the wheel, and calibrate it as usual.

Without that binding part 1 still runs and the file says why part 2
could not.

## Running it

1. Main menu, **Drive**.
2. Pick the **Fanatec CSL Elite** preset and your wheel in **Wheel**.
3. Press **Input delay test**. The car starts on the open test track
   (automatic gearbox).
4. Follow the panel at the top right:
   - 8 s to read the instructions;
   - **Part 1 of 2: per-frame path**, 50 s;
   - a 3 s switch;
   - **Part 2 of 2: physics-thread path**, 50 s.

   The whole time: drive at a steady 40 to 60 km/h and turn the wheel left
   and right, about a quarter turn each way, roughly once a second. Nothing
   to press; the parts switch by themselves.
5. The panel says **done** and shows the file's path. Press Esc for the
   menu.

The file is in the game's save folder, under `input_delay`:
`%APPDATA%\Godot\app_userdata\sim-frontend\input_delay\input_delay_<date>_<time>.txt`
when run from the editor, or the exported game's own save folder.

## What the file holds

- `[setup]`: wheel, preset, CPU, GPU, refresh rate, vsync, frame cap,
  physics rate. No names or serials.
- `[summary]`:
  - `frame_handover_ms`: part 1, front end to physics, the median of
    one-second means. It does not include how old the value already was
    when the front end polled it.
  - `direct_read_ms`: part 2, the physics thread's own read to the end of
    the tick that used it.
  - `frame_path_total_ms`: part 2, how far the front end's steering trails
    the direct read of the same wheel: the per-frame path's whole delay,
    polling and frame included. Needs the weaving; -1 if it could not be
    measured.
- `[samples]`: one row a second for both parts.

Nothing in the physics or force feedback changes. Your own direct bindings
are put back when the test ends, and the session is not saved as a replay.

## Check

`godot --headless --path godot -- --input-delay-check` runs both parts with
4 s each, the computer driving and a stand-in device (no wheel opened), and
passes if the file has both parts and the physics-thread read was timed.
CI runs it.
