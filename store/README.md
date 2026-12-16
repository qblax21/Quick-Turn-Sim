<!-- SPDX-License-Identifier: CC-BY-4.0 -->
# Steam Coming Soon kit (D-199)

Everything a Coming Soon page needs that can be made from the game itself.
Nothing here has been uploaded, and no Steam account has been made: that is
the owner's step.

| File | What |
| --- | --- |
| `description.md` | Short description (270 characters) and the "About this game" text |
| `features.md` | Feature list |
| `system_requirements.md` | Minimum and recommended, from the measured benches (D-187, D-192), each line marked measured or estimate |
| `screenshots/screenshot_1..5_*.png` | Five 1920x1080 stills, through photo mode |
| `trailer_1080p60.mp4` | The trailer, 38 s at 1920x1080 and 60 fps, H.264 with the cars' sound, from the replay viewer's trailer director (x264 CRF 23, about 34 MB; Steam re-encodes uploads) |

## How the media are made

`tools\steam_kit.ps1 -Store -Crf 23` re-makes the screenshots and trailer into this
folder. The computer driver's laps are recorded as replays, and the game
renders them at 1920x1080 with no HUD:

- **Screenshots** go through photo mode: the director picks the shot, and
  photo mode's depth of field is focused on the car, as a player would take
  it (D-199).
- **No tree in the way:** trackside and side cameras skip a view a tree
  blocks (the replay director does this in game too), and a still moves on
  half a second until its view is clear (D-199).
- **The trailer** is cut by the trailer director (the replay viewer's
  automatic camera, D-082): a Ridgeline hot lap, then Harrow in tandem
  behind a computer-driven lead car, with the cars' own engine and tyre
  sound (D-161).

In-game footage only: no renders, no paint-overs.

## Checklist

Done here:

- [x] Short description under 300 characters, no "realistic" or
      "accurate", no claim that is not measured
- [x] About text and feature list
- [x] System requirements, each line marked measured or estimate
- [x] Five screenshots, 1920x1080 (Steam asks for at least five, 1920x1080
      recommended)
- [x] Trailer, 1920x1080, 30 to 60 s, H.264 MP4

For the owner, in Steamworks (needs the Steam account and the app fee):

- [ ] Create the app and pay the Steam Direct fee
- [ ] Store page: paste the short description, About text and
      requirements; upload the screenshots and trailer
- [ ] Capsule art (header 920x430, small 462x174, main 1232x706, vertical
      748x896) and library art: **not made**, they need artwork beyond
      in-game footage
- [ ] Logo: **not made**
- [ ] Tags (suggested: Racing, Simulation, Driving, Automobile Sim; not
      "Realistic", which no measurement backs), genre, languages (English)
- [ ] Content survey and age rating questionnaire
- [ ] Price and "Coming Soon" date; the demo as its own app (D-200)
- [ ] Submit the store page for review (Steam reviews it before Coming
      Soon goes live)

Before going live, check again:

- [ ] System requirements on a real low-end PC (only one fast PC so far)
- [ ] Force-feedback presets tuned on a wheel (not yet)
