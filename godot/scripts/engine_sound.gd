# SPDX-License-Identifier: Apache-2.0
# The engine's sound (D-161): synthesised layers, set per car by ear in the
# sound panel and saved to the car file ([sound]). One model for both uses:
#   - in the game, each layer is a one-second loop played at a pitch and
#     volume from mix() (audio.gd);
#   - for the trailer, render() plays the same loops at the same pitches and
#     volumes offline, from a replay's engine speed and throttle, so the
#     soundtrack is what the game would have played.
# Layers:
#   intake      roar under load: band-passed noise and the firing note, with
#               throttle and engine speed
#   exhaust     the firing pulses and their harmonics, on and off the power
#   overrun     the softer off-throttle exhaust note
#   mechanical  valve train and gear whine: high crank orders, rising with
#               engine speed
#   limiter     the cut at the rev limiter: the exhaust chopped at
#               limiter_hz, with a crackle on each cut
# Presentation only: nothing here feeds back into the simulation. Synthesised
# at start; no recorded samples, so no audio files.
extends RefCounted

const RATE := 22050
# The loops are built for this crank speed; pitch scales from it.
const REF_RPM := 3000.0
const LAYERS := ["intake", "exhaust", "overrun", "mechanical", "limiter"]
# Headroom for the sum of the layers.
const MASTER := 0.55
# The limiter acts above this share of the redline with this much throttle.
const LIMITER_FROM := 0.97
const LIMITER_THROTTLE := 0.5
const DEFAULTS := {"intake_gain": 0.5, "exhaust_gain": 0.8, "mechanical_gain": 0.3,
	"limiter_gain": 0.6, "firing_per_rev": 2.0, "limiter_hz": 14.0}

var params := DEFAULTS.duplicate()
var redline := 7000.0
var loops := {}


func build(p: Dictionary, redline_rpm: float, seed: int = 20261203) -> void:
	params = DEFAULTS.duplicate()
	for k in p:
		params[k] = float(p[k])
	redline = maxf(redline_rpm, 1000.0)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var crank_hz := REF_RPM / 60.0
	var f: float = clampf(params.firing_per_rev, 0.5, 6.0)
	# Orders of the crank speed; each times crank_hz must be a whole number
	# of hertz for a seamless one-second loop, which halves of 50 Hz are.
	loops["exhaust"] = harmonics({0.5 * f: 0.2, f: 1.0, 1.5 * f: 0.25, 2.0 * f: 0.55, 3.0 * f: 0.3, 4.0 * f: 0.15}, crank_hz, rng)
	loops["overrun"] = harmonics({f: 1.0, 2.0 * f: 0.35, 3.0 * f: 0.1}, crank_hz, rng)
	var intake := noise(rng, 1.0, [[crank_hz * f * 4.0, 1.2, 1.0], [1200.0, 1.5, 0.5]], false)
	var note := harmonics({f: 0.5}, crank_hz, rng)
	var ip := maxf(_peak(intake), 0.0001)
	for i in intake.size():
		intake[i] = intake[i] / ip + note[i]
	loops["intake"] = intake
	var whine := harmonics({8.0: 1.0, 12.0: 0.6, 16.0: 0.4, 24.0: 0.2}, crank_hz, rng)
	var tick := noise(rng, 1.0, [[3500.0, 2.0, 1.0]], true)
	var tp := maxf(_peak(tick), 0.0001)
	for i in whine.size():
		whine[i] += 0.3 * tick[i] / tp
	loops["mechanical"] = whine
	loops["limiter"] = noise(rng, 1.0, [[700.0, 1.0, 1.0], [2500.0, 1.2, 0.5]], true)
	for k in loops:
		var pk := maxf(_peak(loops[k]), 0.0001)
		var arr: PackedFloat32Array = loops[k]
		for i in arr.size():
			arr[i] = arr[i] / pk
		loops[k] = arr


# Each layer's [volume 0..1, pitch] at an engine speed and throttle, at
# time `t` s (for the limiter's cut).
func mix(rpm: float, throttle: float, t: float) -> Dictionary:
	var rev := clampf(rpm / redline, 0.0, 1.2)
	var pitch := clampf(rpm, 500.0, 12000.0) / REF_RPM
	var running := clampf(rpm / 400.0, 0.0, 1.0) * MASTER
	var th := clampf(throttle, 0.0, 1.0)
	var intake: float = params.intake_gain * th * (0.25 + 0.75 * rev)
	var exhaust: float = params.exhaust_gain * (0.15 + 0.85 * th) * (0.35 + 0.65 * rev)
	var overrun: float = params.exhaust_gain * (1.0 - th) * 0.5 * (0.3 + 0.7 * rev)
	var mechanical: float = params.mechanical_gain * (0.1 + 0.9 * rev * rev)
	var limiter := 0.0
	if rpm > LIMITER_FROM * redline and th > LIMITER_THROTTLE:
		var cut := fposmod(t * float(params.limiter_hz), 1.0) < 0.5
		if cut:
			intake *= 0.15
			exhaust *= 0.15
			limiter = params.limiter_gain
	return {
		"intake": [running * intake, pitch],
		"exhaust": [running * exhaust, pitch],
		"overrun": [running * overrun, pitch],
		"mechanical": [running * mechanical, pitch],
		"limiter": [running * limiter, pitch * 0.5 + 0.5],
	}


# The engine played offline from `frames`, one [rpm, throttle] per frame
# at `fps`: mono samples at RATE. Volumes are smoothed as the game's are.
func render(frames: Array, fps: float) -> PackedFloat32Array:
	var n := int(frames.size() / fps * RATE)
	var out := PackedFloat32Array()
	out.resize(n)
	var phase := {}
	var level := {}
	for k in LAYERS:
		phase[k] = 0.0
		level[k] = 0.0
	var blend := 1.0 - exp(-14.0 * 64.0 / RATE)
	var m := {}
	for i in n:
		if i % 64 == 0:
			var ft := float(i) / RATE * fps
			var a := mini(int(ft), frames.size() - 1)
			var b := mini(a + 1, frames.size() - 1)
			var w := ft - a
			var rpm: float = lerpf(frames[a][0], frames[b][0], w)
			var th: float = lerpf(frames[a][1], frames[b][1], w)
			m = mix(rpm, th, float(i) / RATE)
			for k in LAYERS:
				level[k] += (m[k][0] - level[k]) * blend
		var s := 0.0
		for k in LAYERS:
			var loop: PackedFloat32Array = loops[k]
			var size := loop.size()
			var p: float = phase[k]
			var j := int(p)
			s += level[k] * lerpf(loop[j], loop[(j + 1) % size], p - j)
			p += m[k][1]
			if p >= size:
				p -= size
			phase[k] = p
		out[i] = s
	return out


# The [sound] section of a car file for these settings.
func toml_section() -> String:
	var src := "set by ear in the game's sound panel (D-161)"
	var lines := ["[sound]", "# The engine's synthesised sound (D-161). Presentation only; never read by the physics."]
	for k in ["intake_gain", "exhaust_gain", "mechanical_gain", "limiter_gain", "firing_per_rev", "limiter_hz"]:
		lines.append("%s = { value = %s, source = \"%s\", confidence = \"placeholder\" }" % [k, str(snappedf(params[k], 0.01)), src])
	return "\n".join(lines) + "\n"


# Replaces (or adds) the [sound] section of the car file at `path`.
func save_to(path: String) -> bool:
	var text := FileAccess.get_file_as_string(path)
	if text == "":
		return false
	var kept := PackedStringArray()
	var skipping := false
	for line in text.split("\n"):
		var head := line.strip_edges()
		if head.begins_with("["):
			skipping = head == "[sound]"
		if not skipping:
			kept.append(line)
	var body := "\n".join(kept).strip_edges(false, true) + "\n\n" + toml_section()
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(body)
	f.close()
	return true


# One second of a sum of sines. `orders` maps multiples of `base_hz` to
# amplitudes; base_hz * order must be a whole number so the loop is seamless.
static func harmonics(orders: Dictionary, base_hz: float, rng: RandomNumberGenerator) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	out.resize(RATE)
	for order in orders:
		var step: float = TAU * round(base_hz * order) / RATE
		var amp: float = orders[order]
		var phase := rng.randf() * TAU
		for i in range(RATE):
			out[i] += amp * sin(phase + step * i)
	return out


# Filtered noise. Each band is [centre Hz, Q, gain]. `crunch` adds a slow
# random envelope, for loose surfaces and crackle.
static func noise(rng: RandomNumberGenerator, seconds: float, bands: Array, crunch: bool) -> PackedFloat32Array:
	var n := int(seconds * RATE)
	var fade := RATE / 8
	var total := n + fade
	var white := PackedFloat32Array()
	white.resize(total)
	var envelope := 1.0
	var target := 1.0
	for i in range(total):
		if crunch:
			if i % 180 == 0:
				target = rng.randf_range(0.25, 1.0)
			envelope += (target - envelope) * 0.02
		white[i] = rng.randf_range(-1.0, 1.0) * envelope
	var mixed := PackedFloat32Array()
	mixed.resize(total)
	for band in bands:
		var w0: float = TAU * band[0] / RATE
		var alpha: float = sin(w0) / (2.0 * band[1])
		var a0 := 1.0 + alpha
		var b0 := alpha / a0
		var a1 := -2.0 * cos(w0) / a0
		var a2 := (1.0 - alpha) / a0
		var gain: float = band[2]
		var x1 := 0.0
		var x2 := 0.0
		var y1 := 0.0
		var y2 := 0.0
		for i in range(total):
			var x := white[i]
			var y := b0 * (x - x2) - a1 * y1 - a2 * y2
			x2 = x1
			x1 = x
			y2 = y1
			y1 = y
			mixed[i] += gain * y
	# Blend the tail into the head so the loop has no click.
	var out := PackedFloat32Array()
	out.resize(n)
	for i in range(n):
		out[i] = mixed[i]
	for i in range(fade):
		var t := float(i) / fade
		out[i] = mixed[i] * t + mixed[n + i] * (1.0 - t)
	return out


static func _peak(a: PackedFloat32Array) -> float:
	var p := 0.0
	for v in a:
		p = maxf(p, absf(v))
	return p
