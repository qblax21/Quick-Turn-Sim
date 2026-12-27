# Tyre heat and grip, by tyre class (D-205)

How each tyre class the game ships turns tread temperature into grip, where
each part of the curve comes from, and what is still guessed.

## What ships

Every car runs **summer road tyres**. There is no semi-slick and no drift
tyre in the game: the Kestrel RC drifts on 205/55 R16 summer tyres.

| Tyre file | Fitted to | Class |
|---|---|---|
| `summer_195_55r16` | Tern GT, Tern GT LSD | summer road |
| `summer_205_55r16` | Kestrel RC | summer road |
| `performance_235_40r19` | Halden E4 | summer road (high-performance) |
| `street_205_45r17`, `summer_225_40r18` | no car | summer road |

## The curve

Grip is the Magic Formula's peak multiplied by a factor of the tread's grip
temperature (0.6 surface, 0.4 core):

- a Gaussian window centred on `optimal_temp_c` with width `temp_window_c`,
  floored at `min_grip_factor`;
- above `overheat_start_c`, a further fade of `overheat_fade_per_k` per
  degree.

Cornering stiffness falls with carcass temperature at
`stiffness_temp_sensitivity_per_k`.

| Part | Value (all five files) | Status | Source |
|---|---|---|---|
| Grip, 30 to 70 C | optimum 30 C, window 38 C: 10 % less grip at 70 C than at 30 C | **measured** for the class | Singh and Sivaramakrishnan (Goodyear), arXiv:2305.18422: Flat-Trac tests of one high-performance summer tyre at 30, 50 and 70 C tread temperature; peak grip about 10 % lower at 70 than at 30 (D-109) |
| Stiffness, 30 to 70 C | 0.006 per K: 22.6 % lower at 70 C | **measured** for the class | the same paper: cornering stiffness 20 to 25 % lower at 70 than at 30 (D-109) |
| Grip below 30 C | the Gaussian's other side: 20 C gives 0.99 of the peak, 10 C 0.96 | **UNVERIFIED** | the published data start at 30 C, the coolest point and the grippiest. Colder grip is an extrapolation of the window's shape, not a measurement |
| Grip floor | 0.85 | **UNVERIFIED** (placeholder) | keeps a very cold or very hot tyre from losing more than 15 % to the window alone; no source |
| Overheat fade above 70 C | 0.42 % per K | **estimated**, from another tyre | Kobayashi, Weber and Gerdes, arXiv:2407.12989, Eq. 20 and Table I: rear friction against temperature fitted while drifting a modified Toyota Supra (D-150). A drift car's rear tyre on track, not this class on a test machine |

## Per car (`tests/tyre_heat_per_car.rs`)

Peak lateral friction over a 0 to 15 degree sweep, nominal load and
pressure, tarmac, relative to 30 C. Every car's front and rear tyres give
the same figures, because the five tyre files share placeholder Magic
Formula coefficients (peak 1.120 at 30 C) as well as the heat curve:

| Tread | 10 C | 20 C | 30 C | 50 C | 70 C | 100 C |
|---|---|---|---|---|---|---|
| All cars, front and rear | 0.964 | 0.990 | 1.000 | 0.964 | 0.900 | 0.774 |
| Status | UNVERIFIED | UNVERIFIED | measured | measured | measured | estimated (other tyre) |

The test holds each tyre to the published 30-to-70 C drop (7 to 13 %; it is
10.0 %) and to grip falling from 30 to 100 C.

The tyre files keep their D-109 source notes unchanged: editing a data
file's text changes its content hash, and every replay, record and ghost
made on it would stop reproducing. This page is where the unverified parts
are marked; `min_grip_factor` already says `placeholder` in the files.

## Classes that do not ship

Searched for D-205: no published, measured temperature-grip curve for a
200-treadwear semi-slick or a drift tyre turned up. What exists are track
tests that say such tyres grip only "in their window", without figures,
and racing-slick work (Farroni and others, Naples) on compounds far from
either. If a semi-slick or drift tyre is added, its curve starts
**UNVERIFIED** until a measurement is found.
