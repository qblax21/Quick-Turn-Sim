# SPDX-License-Identifier: Apache-2.0
# Guided input-delay test (D-207): about two minutes on the player's own
# wheel, timing both ways driver input reaches the physics, written to one
# file to send back.
#
#   1. Per-frame path (PHASE_S): the wheel is read by the front end once a
#      frame and handed to the physics thread. The core times the hand-over.
#   2. Physics-thread path (PHASE_S): the wheel's steering axis is also read
#      directly on the physics thread (the Controls screen's direct binding
#      for steering). The core times the read to the end of the tick that
#      used it, and, because the front end still reads the same wheel,
#      measures how far its steering trails the direct read: the per-frame
#      path's whole delay, polling and frame included.
#
# The driver weaves gently on the open test track the whole time. Display
# and input only: nothing in the physics changes. The player's own direct
# bindings are put back at the end.
extends CanvasLayer

signal finished(path)

const INTRO_S := 8.0
const PHASE_S := 50.0
const GAP_S := 3.0
# Each phase's first seconds are left out while the core's one-second
# window fills with the new path.
const SETTLE_S := 3.0

var sim
var reader
var preset_id := ""
var device_name := ""
var intro_s := INTRO_S
var phase_s := PHASE_S      # shortened by the automated check only
var null_device := false    # the automated check reads a stand-in device
var state := "intro"        # intro, frame, gap, direct, done
var left := INTRO_S
var phase_t := 0.0
var sample_wait := 0.0
var samples: Array = []     # [phase, t, status values...]
var direct_note := ""
var log_path := ""
var frame_ms_max := 0.0
var last_usec := 0

var title: Label
var body: Label
var status: Label


func setup(bridge, reader_ref, preset: String, device: String) -> void:
	sim = bridge
	reader = reader_ref
	preset_id = preset
	device_name = device


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(maxf(get_viewport().get_visible_rect().size.x - 560.0, 24.0), 24)
	panel.custom_minimum_size = Vector2(520, 0)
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
	body.custom_minimum_size = Vector2(496, 0)
	body.add_theme_font_size_override("font_size", 15)
	box.add_child(body)
	status = Label.new()
	status.add_theme_font_size_override("font_size", 22)
	box.add_child(status)
	left = intro_s
	_set_path(false)
	_show()


# The steering binding read on the physics thread: the player's own, or the
# check's stand-in. Empty when the player has none.
func direct_steer_map() -> Dictionary:
	if null_device:
		return {"axes": [{"action": "steer", "device": "null", "axis": 0, "min": -1.0, "center": 0.0, "max": 1.0, "invert": false}], "buttons": []}
	var own: Dictionary = reader.direct_map() if reader != null else {"axes": [], "buttons": []}
	for a in own.axes:
		if a.action == "steer":
			return {"axes": [a], "buttons": []}
	return {}


func _set_path(direct: bool) -> void:
	if not direct:
		sim.set_direct_inputs({"axes": [], "buttons": []})
		return
	var map := direct_steer_map()
	if map.is_empty():
		direct_note = "no steering axis bound for direct reading (Controls screen)"
		return
	if not sim.set_direct_inputs(map):
		direct_note = "direct reading failed: " + sim.last_error()


func _show() -> void:
	var weave := "Drive at a steady 40 to 60 km/h on the open test track and turn the wheel left and right, about a quarter turn each way, roughly once a second. Keep going until the panel says done."
	match state:
		"intro":
			title.text = "Input delay test (about 2 minutes)"
			body.text = "Two parts of %d seconds each, timing how fast your wheel reaches the physics.\n\n%s\n\nNothing to press: the parts switch by themselves." % [int(phase_s), weave]
			status.text = "Starting in %d s" % ceili(left)
		"frame":
			title.text = "Part 1 of 2: per-frame path"
			body.text = weave
			status.text = "%d s left" % ceili(left)
		"gap":
			title.text = "Switching to part 2"
			body.text = "Keep weaving."
			status.text = ""
		"direct":
			title.text = "Part 2 of 2: physics-thread path"
			body.text = weave if direct_note == "" else "Part 2 cannot run: %s. Keep driving; part 1 is still saved." % direct_note
			status.text = "%d s left" % ceili(left)
		"done":
			title.text = "Input delay test: done"
			body.text = "Saved to:\n%s\n\nSend that one file back. Esc returns to the menu." % log_path if log_path != "" else "The file could not be saved."
			status.text = ""


func _process(delta: float) -> void:
	var now := Time.get_ticks_usec()
	if last_usec > 0 and (state == "frame" or state == "direct"):
		frame_ms_max = maxf(frame_ms_max, (now - last_usec) / 1000.0)
	last_usec = now
	if state == "done":
		return
	left -= delta
	if state == "frame" or state == "direct":
		phase_t += delta
		sample_wait -= delta
		if phase_t >= SETTLE_S and sample_wait <= 0.0:
			sample_wait = 1.0
			_sample()
	if left <= 0.0:
		match state:
			"intro":
				state = "frame"
				left = phase_s
				phase_t = 0.0
			"frame":
				state = "gap"
				left = GAP_S
				_set_path(true)
			"gap":
				state = "direct"
				left = phase_s
				phase_t = 0.0
				frame_ms_max = 0.0
			"direct":
				_finish()
	_show()


func _sample() -> void:
	var s: Dictionary = sim.status()
	samples.append([state, phase_t, Engine.get_frames_per_second(),
		s.get("direct_inputs", false),
		s.get("input_delay_frame_ms", 0.0), s.get("input_delay_frame_max_ms", 0.0),
		s.get("input_delay_direct_ms", 0.0), s.get("input_delay_direct_max_ms", 0.0),
		s.get("steer_lag_ms", 0.0) if s.get("steer_lag_measured", false) else -1.0,
		s.get("input_to_ffb_ms", 0.0), s.get("ffb_write_rate_hz", 0.0), frame_ms_max])
	frame_ms_max = 0.0


static func median(values: Array) -> float:
	if values.is_empty():
		return -1.0
	var v := values.duplicate()
	v.sort()
	return v[v.size() / 2]


func _column(phase: String, i: int) -> Array:
	var out: Array = []
	for row in samples:
		if row[0] == phase and float(row[i]) >= 0.0:
			out.append(float(row[i]))
	return out


func summary() -> Dictionary:
	return {
		"frame_handover_ms": median(_column("frame", 4)),
		"frame_handover_max_ms": _column("frame", 5).max() if not _column("frame", 5).is_empty() else -1.0,
		"direct_read_ms": median(_column("direct", 6)),
		"direct_read_max_ms": _column("direct", 7).max() if not _column("direct", 7).is_empty() else -1.0,
		"frame_path_total_ms": median(_column("direct", 8)),
		"lag_samples": _column("direct", 8).size(),
		"fps_frame": median(_column("frame", 2)),
		"fps_direct": median(_column("direct", 2)),
	}


func _finish() -> void:
	state = "done"
	# The player's own direct bindings back as they were.
	if reader != null and not null_device:
		sim.set_direct_inputs(reader.direct_map())
	else:
		sim.set_direct_inputs({"axes": [], "buttons": []})
	var dir := ProjectSettings.globalize_path("user://input_delay")
	DirAccess.make_dir_recursive_absolute(dir)
	var stamp := Time.get_datetime_string_from_system(false, true).replace(":", "").replace("-", "").replace(" ", "_")
	var path := dir.path_join("input_delay_%s.txt" % stamp)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		var sm := summary()
		f.store_line("# Quick Turn Sim input delay test (D-207)")
		f.store_line("# saved %s, version %s" % [Time.get_datetime_string_from_system(), sim.version()])
		f.store_line("")
		f.store_line("[setup]")
		f.store_line("wheel = %s" % device_name)
		f.store_line("ffb_preset = %s" % preset_id)
		f.store_line("os = %s" % OS.get_name())
		f.store_line("cpu = %s (%d threads)" % [OS.get_processor_name(), OS.get_processor_count()])
		f.store_line("gpu = %s" % RenderingServer.get_video_adapter_name())
		f.store_line("refresh_hz = %.1f" % DisplayServer.screen_get_refresh_rate())
		f.store_line("vsync = %d" % DisplayServer.window_get_vsync_mode())
		f.store_line("max_fps = %d" % Engine.max_fps)
		f.store_line("tick_rate_hz = %s" % str(sim.status().get("tick_rate_fixed", 0)))
		f.store_line("direct_note = %s" % (direct_note if direct_note != "" else "none"))
		f.store_line("")
		f.store_line("[summary]")
		f.store_line("# Part 1. Per-frame hand-over: front end to physics, median of 1 s means, ms")
		f.store_line("frame_handover_ms = %.2f" % sm.frame_handover_ms)
		f.store_line("frame_handover_max_ms = %.2f" % sm.frame_handover_max_ms)
		f.store_line("# Part 2. Physics-thread read to end of the tick using it, ms")
		f.store_line("direct_read_ms = %.3f" % sm.direct_read_ms)
		f.store_line("direct_read_max_ms = %.3f" % sm.direct_read_max_ms)
		f.store_line("# Part 2. Front end's steering behind the direct read: the per-frame path's")
		f.store_line("# whole delay, polling and frame included (-1: not measured; it needs weaving)")
		f.store_line("frame_path_total_ms = %.1f" % sm.frame_path_total_ms)
		f.store_line("lag_samples = %d" % sm.lag_samples)
		f.store_line("fps_part1 = %.0f" % sm.fps_frame)
		f.store_line("fps_part2 = %.0f" % sm.fps_direct)
		f.store_line("")
		f.store_line("[samples]")
		f.store_line("part,t_s,fps,direct_on,frame_ms,frame_max_ms,direct_ms,direct_max_ms,steer_lag_ms,input_to_ffb_ms,ffb_write_hz,worst_frame_ms")
		for row in samples:
			f.store_line("%s,%.1f,%.0f,%s,%.3f,%.3f,%.4f,%.4f,%.2f,%.3f,%.0f,%.1f" % row)
		f.close()
		log_path = path
	print("input delay test: ", log_path)
	_show()
	finished.emit(log_path)
