# SPDX-License-Identifier: Apache-2.0
# Engine sound tuning (D-161), F10 while driving: a slider for each layer of
# the synthesised engine (intake, exhaust, mechanical, rev limiter), the
# firing pulses per revolution and the limiter's rate. Sweep plays a load
# and engine-speed sweep through the same sound the car makes: full
# throttle from idle to the redline, two seconds on the limiter, then off
# the power back down. Save writes the [sound] section of the car's file.
# Presentation only.
extends CanvasLayer

signal closed

const SWEEP_S := 8.0

var audio
var car_path := ""
var redline := 7000.0
var idle := 900.0
var sweep_t := -1.0
var status: Label
var sliders := {}


func setup(audio_node, car_file: String, car_info: Dictionary) -> void:
	audio = audio_node
	car_path = car_file
	redline = car_info.get("redline_rpm", 7000.0)
	idle = car_info.get("idle_rpm", 900.0)


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(24, 120)
	add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 14)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	margin.add_child(box)
	var title := Label.new()
	title.text = "Engine sound (F10 closes)"
	title.add_theme_font_size_override("font_size", 20)
	box.add_child(title)
	var p: Dictionary = audio.engine.params
	_slider(box, "Intake", "intake_gain", 0.0, 1.0, 0.01, p)
	_slider(box, "Exhaust", "exhaust_gain", 0.0, 1.0, 0.01, p)
	_slider(box, "Mechanical", "mechanical_gain", 0.0, 1.0, 0.01, p)
	_slider(box, "Rev limiter", "limiter_gain", 0.0, 1.0, 0.01, p)
	_slider(box, "Firing pulses per revolution", "firing_per_rev", 1.0, 4.0, 0.5, p)
	_slider(box, "Limiter cuts per second", "limiter_hz", 5.0, 30.0, 1.0, p)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	box.add_child(row)
	var sweep := Button.new()
	sweep.text = "Sweep"
	sweep.pressed.connect(func() -> void: sweep_t = 0.0)
	row.add_child(sweep)
	var save := Button.new()
	save.text = "Save to the car file"
	save.pressed.connect(_save)
	row.add_child(save)
	var close := Button.new()
	close.text = "Close"
	close.pressed.connect(func() -> void: closed.emit())
	row.add_child(close)
	status = Label.new()
	status.text = car_path.get_file()
	box.add_child(status)


func _slider(box: VBoxContainer, caption: String, key: String, lo: float, hi: float, step: float, p: Dictionary) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.custom_minimum_size = Vector2(230, 0)
	row.add_child(label)
	var s := HSlider.new()
	s.min_value = lo
	s.max_value = hi
	s.step = step
	s.value = p.get(key, lo)
	s.custom_minimum_size = Vector2(220, 0)
	var show := func(v: float) -> void: label.text = "%s  %.2f" % [caption, v]
	show.call(s.value)
	s.value_changed.connect(func(v: float) -> void:
		show.call(v)
		var params: Dictionary = audio.engine.params.duplicate()
		params[key] = v
		if key == "firing_per_rev":
			# A new firing note means new loops.
			audio.set_engine(params, redline)
		else:
			audio.engine.params = params)
	row.add_child(s)
	sliders[key] = s
	box.add_child(row)


# The sweep's engine speed and throttle at `t` s.
func sweep_at(t: float) -> Dictionary:
	if t < 5.0:
		return {"rpm": lerpf(idle, redline * 1.02, minf(t / 3.0, 1.0)), "throttle": 1.0}
	return {"rpm": lerpf(redline, idle, minf((t - 5.0) / 3.0, 1.0)), "throttle": 0.0}


func _process(delta: float) -> void:
	if sweep_t < 0.0:
		return
	sweep_t += delta
	if sweep_t >= SWEEP_S:
		sweep_t = -1.0
		audio.preview = {}
		status.text = "sweep done"
		return
	audio.preview = sweep_at(sweep_t)
	status.text = "sweep: %4.0f rpm, throttle %.0f%%" % [audio.preview.rpm, audio.preview.throttle * 100.0]


func _save() -> void:
	if audio.engine.save_to(car_path):
		status.text = "saved to %s" % car_path
	else:
		status.text = "could not write %s" % car_path


func _exit_tree() -> void:
	if audio:
		audio.preview = {}
