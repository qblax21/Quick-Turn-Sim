# SPDX-License-Identifier: Apache-2.0
# Blind A/B test of a force-feedback preset (D-201). Display and settings
# only: it changes force-feedback settings for the length of the test, never
# the physics, and puts the preset back as it was when the test ends.
#
# A trial compares the preset as written with one change to it (gain up or
# down, more damping, smoother filter, more road feel, a little friction).
# The two are driven one after the other on a fixed route, in a random order
# shown only as "Setting 1" and "Setting 2"; then the driver picks. Each run
# lasts RUN_S seconds from the moment the car moves, and the core's running
# force-feedback totals give each run's clipped share and mean force. Every
# trial goes to user://ffb_ab/ as one CSV row; tools\ffb_ab_propose.py reads
# the file(s) and proposes preset values.
extends CanvasLayer

signal restart_requested
signal finished(path)
signal run_ready

const RUN_S := 30.0
const START_SPEED := 2.0  # m/s: the run starts when the car moves
# Clipping above this on a run counts against that setting (D-189's line).
const CLIP_LIMIT_PERCENT := 2.0

# The one-change variants: parameter, how to make the variant from the
# preset's value, and what it should feel like (shown after the pick).
const VARIANTS := [
	["gain", "x1.2", "stronger overall"],
	["gain", "x0.8", "lighter overall"],
	["damping_nm_s_per_rad", "=0.08", "more damped, calmer on the straight"],
	["lowpass_cutoff_hz", "=30", "smoother, less sharp detail"],
	["road_feel", "=1.5", "more road and kerb texture"],
	["friction_nm", "=0.15", "a little friction, heavier at the centre"],
]

var sim
var settings
var preset_id := ""
var route := ""
var base := {}             # the preset's values at the start
var trials: Array = []
var trial := 0
var run := 0               # 0 or 1 within the trial
var state := "wait"        # wait, drive, between, pick, done
var run_left := RUN_S
var run_s := RUN_S         # shortened by the automated check only
var auto_pick := false     # the automated check picks setting 1
var at_start := {}
var results: Array = []    # per trial: [run 1 stats, run 2 stats]
var seed_used := 0
var log_path := ""
var stamp := ""

var title: Label
var body: Label
var status: Label
var picks: HBoxContainer


func setup(bridge, settings_ref, preset: String, route_name: String) -> void:
	sim = bridge
	settings = settings_ref
	preset_id = preset
	route = route_name
	var cfg: Dictionary = sim.ffb_config()
	for v in VARIANTS:
		base[v[0]] = float(cfg.get(v[0], 0.0))
	seed_used = int(Time.get_unix_time_from_system()) % 100000
	trials = plan(base, seed_used)
	stamp = Time.get_datetime_string_from_system(false, true).replace(":", "").replace("-", "").replace(" ", "_")


# The trials, in a random order and each with a random side for the variant.
# Pure, for the headless test.
static func plan(values: Dictionary, seed: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed
	var out: Array = []
	for v in VARIANTS:
		var b: float = values.get(v[0], 0.0)
		var spec: String = v[1]
		var changed: float = b * spec.substr(1).to_float() if spec.begins_with("x") else spec.substr(1).to_float()
		out.append({"param": v[0], "change": spec, "feel": v[2], "base": b, "variant": changed, "variant_first": rng.randi() % 2 == 1})
	# Fisher-Yates with the same generator.
	for i in range(out.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var t = out[i]
		out[i] = out[j]
		out[j] = t
	return out


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(maxf(get_viewport().get_visible_rect().size.x - 540.0, 24.0), 24)
	panel.custom_minimum_size = Vector2(500, 0)
	add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	margin.add_child(box)
	title = Label.new()
	title.add_theme_font_size_override("font_size", 20)
	box.add_child(title)
	body = Label.new()
	body.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_theme_font_size_override("font_size", 15)
	box.add_child(body)
	status = Label.new()
	status.add_theme_font_size_override("font_size", 22)
	box.add_child(status)
	picks = HBoxContainer.new()
	picks.add_theme_constant_override("separation", 8)
	box.add_child(picks)
	for p in [["1 felt better  [1]", 0], ["2 felt better  [2]", 1], ["No difference  [0]", -1]]:
		var b := Button.new()
		b.text = p[0]
		b.focus_mode = Control.FOCUS_NONE
		var which: int = p[1]
		b.pressed.connect(func() -> void: _pick(which))
		picks.add_child(b)
	picks.visible = false
	session_ready()


# Called by main.gd each time the session (re)starts on the route.
func session_ready() -> void:
	if state == "done":
		return
	_apply_setting()
	state = "wait"
	run_left = run_s
	_show()
	run_ready.emit()


func _setting_values(t: Dictionary, r: int) -> float:
	var variant_now: bool = (r == 0) == t.variant_first
	return t.variant if variant_now else t.base


func _apply_setting() -> void:
	# Back to the preset as written, then the one change for this run.
	for key in base:
		sim.ffb_set(key, base[key])
	var t: Dictionary = trials[trial]
	sim.ffb_set(t.param, _setting_values(t, run))


func _route_text() -> String:
	if route == "drift":
		return "Route: the Proving Ground skidpad. Drive onto the circle and hold steady donuts (either direction), the same way each run."
	return "Route: Lot Autocross. Drive the cone course from the start, the same lines each run; a cone hit does not matter."


func _show() -> void:
	title.text = "Force-feedback A/B test: trial %d of %d" % [trial + 1, trials.size()]
	match state:
		"wait":
			body.text = "%s\n\nSetting %d. The %d s run starts when the car moves." % [_route_text(), run + 1, int(RUN_S)]
			status.text = "Setting %d: drive when ready" % (run + 1)
		"drive":
			status.text = "Setting %d: %d s left" % [run + 1, ceili(run_left)]
		"between":
			body.text = "Setting 2 next, from the start again."
			status.text = "Restarting..."
		"pick":
			body.text = "Which setting felt better: easier to read the grip, nothing harsh or vague? Pick with the buttons or keys 1, 2 and 0."
			status.text = "Your pick?"
	picks.visible = state == "pick"


func _process(delta: float) -> void:
	if state == "wait":
		var speed: float = sim.hud().get("speed", 0.0)
		if speed > START_SPEED:
			at_start = sim.status()
			state = "drive"
			run_left = run_s
			_show()
	elif state == "drive":
		run_left -= delta
		if int(run_left * 4.0) != int((run_left + delta) * 4.0):
			_show()
		if run_left <= 0.0:
			_end_run()


func _end_run() -> void:
	var now: Dictionary = sim.status()
	var ticks: int = now.get("ffb_ticks", 0) - at_start.get("ffb_ticks", 0)
	var clipped: int = now.get("ffb_clipped_ticks", 0) - at_start.get("ffb_clipped_ticks", 0)
	var abs_sum: float = now.get("ffb_abs_output_sum", 0.0) - at_start.get("ffb_abs_output_sum", 0.0)
	var max_nm: float = sim.ffb_config().get("device_max_torque_nm", 0.0)
	var stats := {
		"value": _setting_values(trials[trial], run),
		"clip_percent": 100.0 * clipped / maxf(ticks, 1),
		"mean_nm": max_nm * abs_sum / maxf(ticks, 1),
		"ticks": ticks,
	}
	if results.size() <= trial:
		results.append([])
	results[trial].append(stats)
	if run == 0:
		run = 1
		state = "between"
		_show()
		restart_requested.emit()
	else:
		state = "pick"
		sim.set_paused(true)
		_show()
		if auto_pick:
			_pick.call_deferred(0)


func _unhandled_key_input(event: InputEvent) -> void:
	if state != "pick" or not event.is_pressed():
		return
	match (event as InputEventKey).keycode:
		KEY_1:
			_pick(0)
		KEY_2:
			_pick(1)
		KEY_0:
			_pick(-1)


# `which`: 0 or 1 for the setting picked, -1 for no difference.
func _pick(which: int) -> void:
	if state != "pick":
		return
	var t: Dictionary = trials[trial]
	var choice := "same"
	if which >= 0:
		var variant_picked: bool = (which == 0) == t.variant_first
		choice = "variant" if variant_picked else "base"
	_write_row(t, choice)
	trial += 1
	run = 0
	if trial >= trials.size():
		_finish()
		return
	state = "between"
	_show()
	restart_requested.emit()


func _write_row(t: Dictionary, choice: String) -> void:
	DirAccess.make_dir_recursive_absolute("user://ffb_ab")
	if log_path == "":
		log_path = "user://ffb_ab/ab_%s_%s.csv" % [preset_id, stamp]
		var head := FileAccess.open(log_path, FileAccess.WRITE)
		head.store_line("# Quick Turn Sim force-feedback A/B test (D-201)")
		head.store_line("# preset %s, route %s, %d s runs, seed %d, device %s" % [preset_id, route, int(run_s), seed_used, sim.status().get("device_name", "")])
		head.store_line("trial,param,change,base,variant,variant_first,pick,clip_base_pct,clip_variant_pct,mean_base_nm,mean_variant_nm")
		head.close()
	var r: Array = results[trial]
	var vi := 0 if t.variant_first else 1
	var bi := 1 - vi
	var f := FileAccess.open(log_path, FileAccess.READ_WRITE)
	f.seek_end()
	f.store_line("%d,%s,%s,%.4f,%.4f,%s,%s,%.2f,%.2f,%.3f,%.3f" % [trial + 1, t.param, t.change, t.base, t.variant, str(t.variant_first).to_lower(), choice, r[bi].clip_percent, r[vi].clip_percent, r[bi].mean_nm, r[vi].mean_nm])
	f.close()


func _finish() -> void:
	state = "done"
	restore()
	var lines := PackedStringArray()
	for i in trials.size():
		var t: Dictionary = trials[i]
		var r: Array = results[i]
		var vi := 0 if t.variant_first else 1
		lines.append("%d. %s %s (%s): clipped %.1f %% as written, %.1f %% changed" % [i + 1, t.param, t.change, t.feel, r[1 - vi].clip_percent, r[vi].clip_percent])
	title.text = "Force-feedback A/B test: done"
	body.text = "Your picks are saved to:\n%s\n\nWhat each trial changed (the order was random):\n%s\n\nThe preset is back as it was. Run tools\\ffb_ab_propose.py on the file for proposed values." % [ProjectSettings.globalize_path(log_path), "\n".join(lines)]
	status.text = ""
	picks.visible = false
	finished.emit(ProjectSettings.globalize_path(log_path))


# Puts the preset back: the file's values plus the player's own changes.
func restore() -> void:
	if sim.ffb_config().get("id", "") == preset_id:
		sim.ffb_load_preset(preset_id)
		if settings:
			settings.apply_ffb(sim)
