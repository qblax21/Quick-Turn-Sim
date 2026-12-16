# SPDX-License-Identifier: Apache-2.0
# The store page kit (D-129): from replays of the computer driver, renders
# the five 1920x1080 screenshots a Steam store page needs and the frames of
# a trailer at 60 fps, all in-game footage drawn by the replay viewer's
# camera director (D-082). tools\steam_kit.ps1 records the replays, runs
# this and turns the frames into a video.
#
#   -- --steam-kit=OUT_DIR --ridgeline=R.rpl --ridgeline-from=S
#      --harrow=FOLLOW.rpl --harrow-lead=LEAD.rpl --harrow-from=S
#      [--ridgeline-seconds=18] [--harrow-seconds=20] [--kit-step=1]
#      [--kit-stills-only=1] [--kit-preset=Low|Medium|High]
#
# The trailer is a Ridgeline hot lap, then Harrow in tandem: the follower
# replay with the lead replay (a second computer car started 30 m ahead, as
# the game's tandem mode starts it) drawn beside it. --kit-step=N renders
# every Nth frame only, for a quick look.
extends Node

const ReplayView := preload("res://scripts/replay_view.gd")
const CarView := preload("res://scripts/car_view.gd")
const Capture := preload("res://scripts/capture.gd")
const PhotoMode := preload("res://scripts/photo_mode.gd")
# Screenshots go through photo mode (D-199): the director's shot, then
# photo mode's depth of field focused on the car, as a player would take
# it. Blur kept light so the track still reads.
const STILL_BLUR := 0.08
const EngineSound := preload("res://scripts/engine_sound.gd")
const TyreSmoke := preload("res://scripts/tyre_smoke.gd")
# Smoke run up before a screenshot, s (longer than the smoke lives):
# stills are taken out of order, so their smoke is built up again (D-133).
const STILL_SMOKE_S := 4.5

const SIZE := Vector2i(1920, 1080)
const FPS := 60
# Ridgeline screenshots: [seconds into the segment, shot].
const RIDGELINE_STILLS := [[5.0, "chase_low"], [12.0, "helicopter"]]
# Harrow screenshots: the shots, at the moments the follower slides most
# with the lead within TANDEM_CLOSE_M, at least STILL_GAP_S apart.
const HARROW_STILL_SHOTS := ["tandem", "trackside", "tandem_high"]
const TANDEM_CLOSE_M := 28.0
const STILL_GAP_S := 3.0
# The Harrow segment's shots in turn, and how long each lasts, s.
const TANDEM_SHOTS := ["tandem", "trackside", "tandem_high", "side_track", "tandem"]
const TANDEM_LENGTHS := [4.0, 3.5, 4.5, 3.0, 5.0]

var sim
var camera: Camera3D
var out_dir := ""
var frame_no := 0
var still_no := 0
var step := 1
var stills_only := false
var lead_smoke = null
# The soundtrack (D-161): each segment's engine and tyres, played offline
# from the replay at every frame, joined in order.
var soundtrack := PackedFloat32Array()
var audio_only := false


func _arg(name: String, default: String = "") -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--%s=" % name):
			return a.get_slice("=", 1)
	return default


# Renders everything; returns the process exit code.
func run(bridge, scene_camera: Camera3D, out: String) -> int:
	sim = bridge
	camera = scene_camera
	out_dir = out
	step = maxi(int(_arg("kit-step", "1")), 1)
	stills_only = _arg("kit-stills-only", "") == "1"
	audio_only = _arg("kit-audio-only", "") == "1"
	for sub in ["screenshots", "trailer"]:
		DirAccess.make_dir_recursive_absolute(out_dir.path_join(sub))
	var ridge_from := float(_arg("ridgeline-from", "0"))
	var ridge_len := float(_arg("ridgeline-seconds", "18"))
	var harrow_from := float(_arg("harrow-from", "0"))
	var harrow_len := float(_arg("harrow-seconds", "20"))
	# The lead car's poses first: only one replay is open at a time.
	var lead := await _sample(_arg("harrow-lead"), harrow_from, harrow_len)
	if lead.is_empty():
		printerr("steam kit: could not read the lead replay: ", sim.last_error())
		return 1
	if not await _segment("ridgeline", _arg("ridgeline"), ridge_from, ridge_len, []):
		return 1
	if not await _segment("harrow", _arg("harrow"), harrow_from, harrow_len, lead):
		return 1
	_write_wav(out_dir.path_join("trailer_audio.wav"), soundtrack)
	print("steam kit: %d trailer frames, %d screenshots and %.1f s of sound in %s" % [frame_no, still_no, soundtrack.size() / float(EngineSound.RATE), out_dir])
	return 0


# Opens a replay and waits until it is prepared up to `to` seconds.
func _open(path: String, to: float) -> bool:
	if not sim.replay_open(path):
		return false
	while sim.replay_info().get("prepared", 0.0) < minf(to, sim.replay_info().get("duration", 0.0) - 0.01):
		sim.replay_prepare(20000)
		await get_tree().process_frame
	return true


# The poses of a replay at every trailer frame from `from` for `length` s.
func _sample(path: String, from: float, length: float) -> Array:
	var out: Array = []
	if not await _open(path, from + length + 1.0):
		return out
	for k in int(length * FPS):
		out.append(sim.replay_frame(from + float(k) / FPS))
	sim.replay_close()
	return out


# One trailer segment: the replay through the director's shots, with the
# lead car if there is one, plus this segment's screenshots.
func _segment(name: String, path: String, from: float, length: float, lead: Array) -> bool:
	if not await _open(path, from + length + 1.0):
		printerr("steam kit: could not open %s: %s" % [path, sim.last_error()])
		return false
	_score(from, length)
	if audio_only:
		sim.replay_close()
		return true
	var view = ReplayView.new()
	view.setup(sim, camera)
	add_child(view)
	await get_tree().process_frame
	view.layer.visible = false
	view.playing = false
	var lead_view = null
	if not lead.is_empty():
		lead_view = CarView.new()
		add_child(lead_view)
		lead_view.build(sim.car_info())
		lead_smoke = TyreSmoke.new()
		add_child(lead_smoke)
		lead_smoke.setup(sim.car_info(), view.smoke_quality)
	var tandem := not lead.is_empty()
	var shots: Array = _tandem_shots(from, from + length) if tandem else view.shot_list(from, from + length)
	var shot := 0
	for k in range(0, int(length * FPS) if not stills_only else 0, step):
		var t := from + float(k) / FPS
		while shot < shots.size() - 1 and t >= shots[shot][2]:
			shot += 1
			view.post_index = -1
		var xform := _pose(view, lead_view, lead, k, t, float(step) / FPS)
		_camera(view, shots[shot][0], xform, lead_view, t - shots[shot][1])
		var image: Image = await Capture.render_size(self, camera, SIZE)
		frame_no += 1
		image.save_png(out_dir.path_join("trailer/frame_%05d.png" % frame_no))
	var stills: Array = _tandem_stills(lead, from, length) if tandem else []
	if not tandem:
		for r in RIDGELINE_STILLS:
			stills.append([int(r[0] * FPS), r[1]])
	for s in stills:
		var t: float = from + float(s[0]) / FPS
		# Build the smoke up over the seconds before the still.
		for j in range(maxi(s[0] - int(STILL_SMOKE_S * FPS), 0), s[0]):
			_pose(view, lead_view, lead, j, from + float(j) / FPS, 1.0 / FPS)
			await get_tree().process_frame
		var xform := _pose(view, lead_view, lead, s[0], t, 1.0 / FPS)
		view.post_index = -1
		_camera(view, s[1], xform, lead_view, 1.0)
		# A tree between the camera and the car: go on half a second at a
		# time (up to 3 s) until the view is clear.
		var k: int = s[0]
		var tries := 0
		while _blocked(view) and tries < 6:
			for j in range(k + 1, k + FPS / 2 + 1):
				xform = _pose(view, lead_view, lead, j, from + float(j) / FPS, 1.0 / FPS)
				await get_tree().process_frame
			k += FPS / 2
			_camera(view, s[1], xform, lead_view, 1.0)
			tries += 1
		if tries > 0:
			print("steam kit: still %d moved %.1f s on for a clear view" % [still_no + 1, tries * 0.5])
		var photo = PhotoMode.new()
		photo.setup(camera)
		add_child(photo)
		photo.layer.visible = false
		photo.place(camera.global_transform)
		# Focus on the car as drawn (the replay car; the follower in tandem).
		var focus: float = camera.global_position.distance_to(view.car_view.global_position)
		print("steam kit: still %d focus %.1f m" % [still_no + 1, focus])
		photo.set_view(camera.fov, focus, STILL_BLUR, true)
		var image: Image = await photo.capture_size(SIZE)
		photo.leave()
		still_no += 1
		image.save_png(out_dir.path_join("screenshots/screenshot_%d_%s.png" % [still_no, name]))
	if lead_view:
		lead_view.queue_free()
	if lead_smoke:
		lead_smoke.queue_free()
		lead_smoke = null
	view.close()
	view.queue_free()
	await get_tree().process_frame
	return true


# This segment's sound (D-161): the replay's engine speed and throttle at
# every frame through the car's engine model, and the tyres' squeal from
# their slip as the game's audio works it out, mixed and appended.
func _score(from: float, length: float) -> void:
	var info: Dictionary = sim.car_info()
	var engine = EngineSound.new()
	engine.build(info.get("sound", {}), info.get("redline_rpm", 7000.0))
	var frames: Array = []
	var squeal: Array = []
	for k in int(length * FPS):
		var f: Dictionary = sim.replay_frame(from + float(k) / FPS)
		frames.append([f.get("engine_rpm", 0.0), f.get("throttle", 0.0)])
		squeal.append(_squeal(f))
	var engine_part: PackedFloat32Array = engine.render(frames, FPS)
	# Squeal: the game's two-band noise loop, louder and higher with slip.
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261115
	var loop: PackedFloat32Array = EngineSound.noise(rng, 2.0, [[900.0, 8.0, 1.0], [1400.0, 8.0, 0.6]], false)
	var pk := 0.0001
	for v in loop:
		pk = maxf(pk, absf(v))
	var phase := 0.0
	var level := 0.0
	var blend := 1.0 - exp(-14.0 / EngineSound.RATE)
	for i in engine_part.size():
		var q: float = squeal[mini(int(float(i) / EngineSound.RATE * FPS), squeal.size() - 1)]
		level += (q * 0.55 - level) * blend
		var j := int(phase)
		engine_part[i] += 0.5 * level * loop[j] / pk
		phase += 0.85 + 0.3 * q
		if phase >= loop.size():
			phase -= loop.size()
	soundtrack.append_array(engine_part)


# How hard the tyres slide, 0 to 1, as audio.gd weighs it (tarmac).
static func _squeal(f: Dictionary) -> float:
	var sr: PackedFloat32Array = f.get("slip_ratio", PackedFloat32Array())
	var sa: PackedFloat32Array = f.get("slip_angle", PackedFloat32Array())
	var ld: PackedFloat32Array = f.get("load", PackedFloat32Array())
	var n := mini(sr.size(), mini(sa.size(), ld.size()))
	if n == 0:
		return 0.0
	var speed: float = absf(f.get("speed", 0.0))
	var moving := clampf(speed / 3.0, 0.0, 1.0)
	var total := 0.0
	for i in n:
		var weight := clampf(ld[i] / 4000.0, 0.0, 1.5)
		var lateral := tan(clampf(sa[i], -1.2, 1.2)) * moving
		var slide := sqrt(sr[i] * sr[i] + lateral * lateral)
		var t := clampf((slide - 0.07) / 0.23, 0.0, 1.0)
		total += weight * t * t * (3.0 - 2.0 * t)
	return clampf(total / n, 0.0, 1.0)


# 16-bit mono WAV of `samples`, peak-normalised to -1 dBFS.
static func _write_wav(path: String, samples: PackedFloat32Array) -> void:
	var peak := 0.0001
	for v in samples:
		peak = maxf(peak, absf(v))
	var g := 0.89 / peak
	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	for i in samples.size():
		bytes.encode_s16(i * 2, int(clampf(samples[i] * g, -1.0, 1.0) * 32767.0))
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = EngineSound.RATE
	wav.stereo = false
	wav.data = bytes
	wav.save_to_wav(path)


# The Harrow shot list: `[kind, start, end]`, as the director's.
func _tandem_shots(from: float, to: float) -> Array:
	var shots: Array = []
	var t := from
	var k := 0
	while t < to - 0.05:
		var length: float = TANDEM_LENGTHS[k % TANDEM_LENGTHS.size()]
		shots.append([TANDEM_SHOTS[k % TANDEM_SHOTS.size()], t, minf(t + length, to)])
		t += length
		k += 1
	return shots


# Frames for the Harrow screenshots: `[frame, shot]` where the follower's
# slide is largest with the lead close ahead.
func _tandem_stills(lead: Array, from: float, length: float) -> Array:
	var scored: Array = []
	var n := int(length * FPS)
	for k in range(2, n - 2, 6):
		var a: Dictionary = sim.replay_frame(from + float(k - 2) / FPS)
		var b: Dictionary = sim.replay_frame(from + float(k + 2) / FPS)
		if a.is_empty() or b.is_empty() or k >= lead.size() or lead[k].is_empty():
			continue
		var move: Vector3 = b.transform.origin - a.transform.origin
		move.y = 0.0
		var nose: Vector3 = -b.transform.basis.z
		nose.y = 0.0
		if move.length() < 0.1:
			continue
		var slip := rad_to_deg(move.angle_to(nose))
		var gap: float = lead[k].transform.origin.distance_to(b.transform.origin)
		if gap < TANDEM_CLOSE_M and gap > 6.0:
			scored.append([slip, k])
	scored.sort_custom(func(x, y): return x[0] > y[0])
	var picked: Array = []
	for e in scored:
		if picked.size() == HARROW_STILL_SHOTS.size():
			break
		var far := true
		for p in picked:
			if absi(p[0] - e[1]) < int(STILL_GAP_S * FPS):
				far = false
		if far:
			picked.append([e[1], HARROW_STILL_SHOTS[picked.size()]])
	return picked


# Whether the camera's view of the car is blocked: a tree or the ground
# between them, or a tree close in the picture (D-199).
func _blocked(view) -> bool:
	var car: Vector3 = view.car_view.global_position + Vector3.UP * 0.6
	return view.tree_in_view(camera.global_position, car) or view.ground_in_view(camera.global_position, car) or _tree_in_frame(view)


# Whether a tree close to the camera (within 12 m) is in the picture: off
# the line to the car it still fills part of the frame (D-199).
func _tree_in_frame(view) -> bool:
	view._need_trees()
	var pos := camera.global_position
	var fwd := -camera.global_transform.basis.z
	var f2 := Vector2(fwd.x, fwd.z).normalized()
	var half := atan(tan(deg_to_rad(camera.fov) * 0.5) * float(SIZE.x) / float(SIZE.y))
	for i in view.trees.size():
		var d2 := Vector2(view.trees[i].x - pos.x, view.trees[i].z - pos.z)
		var d := d2.length()
		if d > 12.0 or d < 0.01:
			continue
		var reach := atan(1.7 * view.tree_sizes[i] / d)
		if absf(f2.angle_to(d2 / d)) < half + reach:
			return true
	return false


# Places the camera for a shot: the replay director's, or one of the two
# that keep both tandem cars in frame.
func _camera(view, kind: String, xform: Transform3D, lead_view, shot_t: float) -> void:
	if not kind.begins_with("tandem") or lead_view == null:
		view._shot_camera("chase_low" if kind.begins_with("tandem") else kind, xform, shot_t)
		return
	var follow := xform.origin
	var ahead: Vector3 = lead_view.global_position
	var mid := (follow + ahead) * 0.5 + Vector3.UP * 0.6
	var dir := ahead - follow
	dir.y = 0.0
	var gap := dir.length()
	dir = dir.normalized() if gap > 0.1 else -xform.basis.z
	var side := dir.cross(Vector3.UP).normalized()
	camera.attributes = null
	if kind == "tandem":
		# Low behind the follower, looking up the road past it at the lead.
		camera.global_position = follow - dir * 7.0 + side * 2.0 + Vector3.UP * 1.6
		# The other side if a tree is in the way (D-199).
		camera.look_at(mid + dir * 2.0, Vector3.UP)
		if _blocked(view):
			camera.global_position = follow - dir * 7.0 - side * 2.0 + Vector3.UP * 1.6
			camera.look_at(mid + dir * 2.0, Vector3.UP)
		camera.fov = 50.0
	else:
		# High and to the side, both cars in the frame.
		camera.global_position = mid - dir * (0.4 * gap + 8.0) + side * (0.5 * gap + 10.0) + Vector3.UP * (0.3 * gap + 9.0)
		camera.look_at(mid, Vector3.UP)
		camera.fov = 45.0


# Places the cars at `t` (frame `k` of the segment); the replay car's
# transform, for the camera.
func _pose(view, lead_view, lead: Array, k: int, t: float, smoke_dt: float) -> Transform3D:
	var frame: Dictionary = sim.replay_frame(t)
	if frame.is_empty():
		return view.car_view.global_transform
	view.time = t
	view.car_view.set_seat_view(false)
	view.car_view.update(frame.transform, frame.wheels, frame.steering_wheel_angle)
	view.smoke_at(frame, smoke_dt)
	view.world.update_cones(sim.replay_cones(t))
	if lead_view and k < lead.size() and not lead[k].is_empty():
		lead_view.update(lead[k].transform, lead[k].wheels, lead[k].steering_wheel_angle)
		if lead_smoke:
			lead_smoke.update(lead[k].transform, lead[k].wheels, lead[k])
			lead_smoke.step(smoke_dt)
	return frame.transform
