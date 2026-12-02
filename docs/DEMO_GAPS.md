# Demo readiness: the gaps, ranked

Written 2026-12-02. A Steam Coming Soon page needs only store assets, store
text and a trailer. A playable demo is needed later, for Next Fest or a
public demo.

**Critical path to a Coming Soon page:** 1, 2, 3 (trailer audio only) and 5.
Items 4, 6 and 7 make it a good page rather than just a live one.

| Rank | Gap | Rough size | Status |
|---|---|---|---|
| 1 | **Capsule art.** None exists: header 920x430, small 462x174, main 1232x706, vertical 748x896, library hero and logo. Steam won't publish a page without it, and it's what people click. | 1–3 days for an artist; not something the code side can make at this quality. | Open (needs an artist) |
| 2 | **Steamworks setup.** Partner account ($100 fee), app ID, tax and bank details, depot config and an upload script. Nothing is integrated yet (docs/STEAM.md). | About 1 day of the owner's time, plus Valve's review of about a week. | Open (owner) |
| 3 | **Trailer and sound.** The 38 s trailer is silent, and the engine sound is a synthesised placeholder nobody has tuned by ear. | Tuning the synth by ear: 1–2 days. Recorded samples: a week or more. | Open |
| 4 | **Wheel force feedback checked on the real wheel.** The store text still marks the presets [UNMEASURED]. STATUS items 1 and 2 cover this. | One evening with the CSL Elite, plus a short retune. | Open (owner) |
| 5 | **Remove or measure the [UNMEASURED] claims** in STORE_PAGE.md: specs, the wheel, the download size on Steam. | Half a day once items 4 and 7 are done. | Open (waits on 4 and 7) |
| 6 | **Visual look of the environment.** The terrain is a smooth interpolation away from the road, with sparse scenery. Screenshots sell the page. | The biggest item: 1–3 weeks for one track, done properly. | Open |
| 7 | **Testing on other machines.** Everything has been measured on one RTX 3060. Spec claims need about 5 outside testers running `Run render bench.bat`. | Setup is done; a week of waiting on people. | Open (needs testers) |
| 8 | **First run and menus.** Default controls and gamepad curves are untuned, there's no first-time guidance, and unfinished modes must be hidden or marked. | 2–3 days. | Partly done: unfinished cars are marked in the championship menu (D-153) |
| 9 | **Content breadth.** 4 cars, 3 demo tracks and the 4-event championship are enough for a 30–60 minute demo. | Nothing needed now. | Done |
