# An online time-trial board without live netcode (D-167)

Status: design only. The game keeps and checks records locally today.

## What a record is

A time-trial record (`.qtr`) is one counted lap: the car, track, setup,
data hash and build it was driven on, the full simulation state at the
start of the lap, every tick's inputs through it, a state hash every 250
ticks, and the lap time it claims. Inputs are stored compactly (about 32 KB
for a two-minute lap).

## How a server checks one

The simulation is deterministic: the same build, data and inputs give the
same state, bit for bit, on Windows and Linux (D-149). So a server needs no
live connection to the player, only the record:

1. Accept an upload only for a build and data hash the server holds (the
   same release the player runs). Older builds get their own board or are
   refused, since physics changes move lap times.
2. Run `qts-sim trial-verify FILE.qtr` (or the same library call) in a
   sandboxed worker: it rebuilds the session from the record's header,
   restores the start state, re-simulates every input headless and
   compares each state hash and the final lap time.
3. Publish the time only if it verifies. A record that was edited, or
   whose time was typed in, fails at the first hash after the change.

Checking costs about the lap's length in CPU time or less (one thread,
roughly 40 to 90 microseconds a tick), so a small worker pool keeps up with a
board of modest size. Verified records can be offered for download as
ghosts, since they replay exactly.

## What it does not stop

- **A start state that was itself edited.** The record carries the state
  at the lap's start, and a server cannot tell how the car got there. A
  server should also check that state: speed and position plausible for
  the start line, tyres and fuel as an out lap leaves them, and no state
  outside what the out lap could produce. Uploading the whole session from
  the pit lane closes this, at the cost of a larger file.
- **Inputs made by a program** (a bot driving perfectly). Re-simulation
  proves the inputs drive that lap, not that a person made them. Boards
  usually live with this, or look at input statistics.
- **A modified build.** The build and data hashes must match the server's;
  the server never trusts a record's own claim of which build made it
  beyond choosing which binary to verify with.
