# SPDX-License-Identifier: Apache-2.0
# Placeholder sound, synthesised at start-up: no recorded samples. Each sound
# is a short loop whose pitch and volume follow values the simulation core
# reports (engine speed, slip, load, speed). Presentation only: nothing here
# feeds back into the simulation.
extends Node

const EngineSound := preload("res://scripts/engine_sound.gd")

const RATE := 22050
const SMOOTHING_PER_S := 14.0
# Engine loop is built for this crank speed; pitch scales from it.
const ENGINE_REF_RPM := 3000.0
const MOTOR_REF_RPM := 6000.0
const LOOSE_SURFACES := ["gravel", "dirt", "grass"]

var players := {}
var levels := {}
var electric := false
var loose := PackedByteArray()
var active := false
var muted := false
# One-shot thump for hits on trees and barriers.
var thump: AudioStreamPlayer
var impacts_heard := -1
# The engine's layers (D-161), built for the car at start.
var engine = EngineSound.new()
var clock := 0.0
# While the sound panel sweeps: {"rpm": .., "throttle": ..} in place of the
# car's (D-161).
var preview := {}


func _ready() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261115
	set_engine({}, 7000.0)
	_add("motor", EngineSound.harmonics({6.0: 1.0, 12.0: 0.3, 18.0: 0.15, 24.0: 0.06}, MOTOR_REF_RPM / 60.0, rng))
	_add("squeal", EngineSound.noise(rng, 2.0, [[900.0, 8.0, 1.0], [1400.0, 8.0, 0.6]], false))
	_add("loose", EngineSound.noise(rng, 2.0, [[500.0, 0.6, 1.0], [1800.0, 0.8, 0.5]], true))
	_add("road", EngineSound.noise(rng, 2.0, [[140.0, 0.7, 1.0]], false))
	_add("wind", EngineSound.noise(rng, 2.0, [[1500.0, 0.5, 1.0]], false))
	# Gears grinding: harsh, rattling metal.
	_add("grind", EngineSound.noise(rng, 1.0, [[2600.0, 3.0, 1.0], [4100.0, 4.0, 0.7], [700.0, 2.0, 0.4]], true))
	_add_thump(rng)


# (Re)builds the engine layers for a car's [sound] settings (D-161).
func set_engine(sound: Dictionary, redline_rpm: float) -> void:
	engine.build(sound, redline_rpm)
	for k in EngineSound.LAYERS:
		var key: String = "eng_" + k
		var playing: bool = players.has(key) and players[key].playing
		if players.has(key):
			players[key].queue_free()
			players.erase(key)
		_add(key, engine.loops[k])
		levels[key] = 0.0
		if playing:
			players[key].play()


# The car's engine loops made on a worker thread (D-195: about 60 ms of
# arithmetic, which froze a VR headset as one frame), then the rest of
# start() here. Pure arithmetic on its own objects: nothing it touches is
# shared until the task is done.
func start_paced(car_info: Dictionary, track_info: Dictionary) -> void:
	var made = EngineSound.new()
	var encoded := {}
	var sound: Dictionary = car_info.get("sound", {})
	var redline: float = car_info.get("redline_rpm", 7000.0)
	var task := WorkerThreadPool.add_task(func():
		made.build(sound, redline)
		for k in EngineSound.LAYERS:
			encoded[k] = _encode(made.loops[k]))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	engine = made
	for k in EngineSound.LAYERS:
		var key: String = "eng_" + k
		if players.has(key):
			players[key].queue_free()
			players.erase(key)
		_add_bytes(key, encoded[k])
		levels[key] = 0.0
	electric = car_info.get("electric", false)
	_start_rest(track_info)


static func _encode(samples: PackedFloat32Array) -> PackedByteArray:
	var peak := 0.0001
	for v in samples:
		peak = maxf(peak, absf(v))
	var bytes := PackedByteArray()
	bytes.resize(samples.size() * 2)
	for i in range(samples.size()):
		bytes.encode_s16(i * 2, int(samples[i] / peak * 0.9 * 32767.0))
	return bytes


func _add(key: String, samples: PackedFloat32Array) -> void:
	_add_bytes(key, _encode(samples))


func _add_bytes(key: String, bytes: PackedByteArray) -> void:
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = RATE
	stream.stereo = false
	stream.data = bytes
	stream.loop_mode = AudioStreamWAV.LOOP_FORWARD
	stream.loop_begin = 0
	stream.loop_end = bytes.size() / 2
	var player := AudioStreamPlayer.new()
	player.stream = stream
	player.volume_db = -80.0
	add_child(player)
	players[key] = player
	levels[key] = 0.0


# A short thud: a low tone and a burst of noise, both dying away quickly.
func _add_thump(rng: RandomNumberGenerator) -> void:
	var count := int(RATE * 0.4)
	var bytes := PackedByteArray()
	bytes.resize(count * 2)
	var smooth := 0.0
	for i in range(count):
		var t := float(i) / RATE
		# Low-passed noise for the crunch, a falling tone for the weight.
		smooth += (rng.randf_range(-1.0, 1.0) - smooth) * 0.25
		var tone := sin(TAU * (85.0 - 60.0 * t) * t) * exp(-t * 11.0)
		var crunch := smooth * exp(-t * 28.0)
		bytes.encode_s16(i * 2, int(clampf(tone * 0.7 + crunch * 0.9, -1.0, 1.0) * 0.9 * 32767.0))
	var stream := AudioStreamWAV.new()
	stream.format = AudioStreamWAV.FORMAT_16_BITS
	stream.mix_rate = RATE
	stream.stereo = false
	stream.data = bytes
	thump = AudioStreamPlayer.new()
	thump.stream = stream
	add_child(thump)


func start(car_info: Dictionary, track_info: Dictionary) -> void:
	electric = car_info.get("electric", false)
	set_engine(car_info.get("sound", {}), car_info.get("redline_rpm", 7000.0))
	_start_rest(track_info)


func _start_rest(track_info: Dictionary) -> void:
	loose = PackedByteArray()
	for id in track_info.get("surface_ids", PackedStringArray()):
		loose.append(1 if id in LOOSE_SURFACES else 0)
	impacts_heard = -1
	active = true
	for key in players:
		levels[key] = 0.0
		players[key].volume_db = -80.0
		players[key].play()


func stop() -> void:
	active = false
	for key in players:
		players[key].stop()


func toggle_mute() -> void:
	muted = not muted


func _smoothstep(lo: float, hi: float, x: float) -> float:
	var t := clampf((x - lo) / (hi - lo), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


func _drive(key: String, level: float, pitch: float, delta: float) -> void:
	var blend := 1.0 - exp(-SMOOTHING_PER_S * delta)
	levels[key] += (level - levels[key]) * blend
	var player: AudioStreamPlayer = players[key]
	player.volume_db = linear_to_db(maxf(levels[key], 0.0001))
	player.pitch_scale = clampf(pitch, 0.05, 4.0)


func update(hud: Dictionary, input: Dictionary, delta: float, paused: bool) -> void:
	if not active:
		return
	var master := 0.0 if (paused or muted) else 1.0
	# A hit the core reported since the last frame: louder for a harder one.
	var impacts: int = hud.get("impact_count", 0)
	if impacts != impacts_heard:
		if impacts_heard >= 0 and master > 0.0:
			thump.volume_db = lerpf(-16.0, 0.0, clampf(hud.get("impact_impulse", 0.0) / 8000.0, 0.0, 1.0))
			thump.pitch_scale = randf_range(0.9, 1.1)
			thump.play()
		impacts_heard = impacts
	var speed: float = absf(hud.get("speed", 0.0))
	var rpm: float = hud.get("engine_rpm", 0.0)
	var throttle: float = clampf(input.get("throttle", 0.0), 0.0, 1.0)
	clock += delta
	if not preview.is_empty():
		rpm = preview.rpm
		throttle = preview.throttle
		master = 0.0 if muted else 1.0

	if electric:
		var power: float = maxf(hud.get("drive_power_w", 0.0), hud.get("regen_power_w", 0.0))
		var load := clampf(power / 250000.0, 0.0, 1.0)
		var turning := clampf(rpm / 300.0, 0.0, 1.0)
		_drive("motor", master * turning * (0.04 + 0.3 * load), 0.2 + rpm / MOTOR_REF_RPM * 0.8, delta)
		for k in EngineSound.LAYERS:
			_drive("eng_" + k, 0.0, 1.0, delta)
	else:
		var m: Dictionary = engine.mix(rpm, throttle, clock)
		for k in EngineSound.LAYERS:
			_drive("eng_" + k, master * m[k][0], m[k][1], delta)
		_drive("motor", 0.0, 1.0, delta)

	# Tires: how hard each one is sliding, weighted by its load.
	var slip_ratio: PackedFloat32Array = hud.get("slip_ratio", PackedFloat32Array())
	var slip_angle: PackedFloat32Array = hud.get("slip_angle", PackedFloat32Array())
	var load_n: PackedFloat32Array = hud.get("load", PackedFloat32Array())
	var surface: PackedInt32Array = hud.get("surface", PackedInt32Array())
	var moving := clampf(speed / 3.0, 0.0, 1.0)
	var driven := 1.0 if (speed > 0.5 or throttle > 0.1) else 0.0
	var squeal := 0.0
	var crunch := 0.0
	var count := mini(mini(slip_ratio.size(), slip_angle.size()), mini(load_n.size(), surface.size()))
	for i in range(count):
		var weight := clampf(load_n[i] / 4000.0, 0.0, 1.5)
		var lateral := tan(clampf(slip_angle[i], -1.2, 1.2)) * moving
		var slide := sqrt(slip_ratio[i] * slip_ratio[i] * driven + lateral * lateral)
		var on_loose: bool = surface[i] >= 0 and surface[i] < loose.size() and loose[surface[i]] == 1
		if on_loose:
			crunch += weight * (0.35 * clampf(speed / 20.0, 0.0, 1.0) + _smoothstep(0.05, 0.4, slide))
		else:
			squeal += weight * _smoothstep(0.07, 0.30, slide)
	if count > 0:
		squeal /= count
		crunch /= count
	_drive("squeal", master * clampf(squeal, 0.0, 1.0) * 0.55, 0.85 + 0.3 * clampf(squeal, 0.0, 1.0), delta)
	_drive("loose", master * clampf(crunch, 0.0, 1.0) * 0.6, 0.8 + speed / 60.0, delta)
	_drive("road", master * clampf(speed / 40.0, 0.0, 1.0) * 0.3, 0.6 + speed / 50.0, delta)
	var grind_rpm: float = clampf(hud.get("engine_rpm", 0.0) / 3000.0, 0.4, 2.0)
	_drive("grind", master * (0.45 if hud.get("grinding", false) else 0.0), grind_rpm, delta)
	var wind := clampf(speed / 45.0, 0.0, 1.0)
	_drive("wind", master * wind * wind * 0.3, 0.7 + speed / 80.0, delta)
