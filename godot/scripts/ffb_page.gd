# SPDX-License-Identifier: Apache-2.0
# Force feedback while driving (D-183), opened from the pause menu: what the
# wheel is being sent right now and the preset's sliders. The same sliders
# as the input setup screen (input_setup.gd FFB_SLIDERS); a change takes
# effect at once and is kept for the preset, as there.
extends CanvasLayer

const InputSetup := preload("res://scripts/input_setup.gd")

signal closed

var sim
var settings
var preset_id := ""
var output_bar: ProgressBar
var live: Label
var first: Control


func setup(bridge, store) -> void:
	sim = bridge
	settings = store


func _ready() -> void:
	layer = 11
	var shade := ColorRect.new()
	shade.color = Color(0, 0, 0, 0.55)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(shade)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(900, 620)
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 20)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)
	var config: Dictionary = sim.ffb_config()
	preset_id = config.get("id", "")
	var title := Label.new()
	title.text = "Force feedback: %s" % config.get("name", preset_id)
	title.add_theme_font_size_override("font_size", 24)
	box.add_child(title)
	# Live strength: the share of the base's peak sent this frame.
	output_bar = ProgressBar.new()
	output_bar.max_value = 1.0
	output_bar.show_percentage = false
	output_bar.custom_minimum_size = Vector2(0, 18)
	box.add_child(output_bar)
	live = Label.new()
	live.add_theme_font_size_override("font_size", 15)
	box.add_child(live)
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.follow_focus = true
	box.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(rows)
	for entry in InputSetup.FFB_SLIDERS:
		if config.has(entry[0]):
			_slider_row(rows, entry, config)
	var hint := Label.new()
	hint.text = "Up and down pick a slider, left and right move it. Back (or Esc) returns to the pause menu."
	hint.add_theme_font_size_override("font_size", 13)
	box.add_child(hint)
	var back := Button.new()
	back.text = "Back"
	back.custom_minimum_size = Vector2(160, 40)
	back.pressed.connect(close)
	box.add_child(back)
	if first == null:
		first = back
	first.grab_focus.call_deferred()
	_process(0.0)


func _slider_row(parent: Control, entry: Array, config: Dictionary) -> void:
	var key: String = entry[0]
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = entry[1]
	label.custom_minimum_size = Vector2(320, 0)
	row.add_child(label)
	var slider := HSlider.new()
	slider.min_value = entry[2]
	slider.max_value = entry[3]
	slider.step = entry[4]
	slider.value = config.get(key, entry[2])
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.focus_mode = Control.FOCUS_ALL
	row.add_child(slider)
	var readout := Label.new()
	readout.custom_minimum_size = Vector2(90, 0)
	readout.text = str(snappedf(slider.value, entry[4]))
	row.add_child(readout)
	slider.value_changed.connect(func(v: float) -> void:
		readout.text = str(snappedf(v, entry[4]))
		if sim.ffb_set(key, v):
			settings.set_ffb(preset_id, key, v)
		else:
			live.text = sim.last_error())
	if entry.size() > 5:
		row.tooltip_text = entry[5]
	parent.add_child(row)
	if first == null:
		first = slider


func close() -> void:
	settings.save()
	closed.emit()


func _process(_delta: float) -> void:
	var s: Dictionary = sim.status()
	var out: float = s.get("ffb_output", 0.0)
	var clipped: bool = s.get("ffb_clipped", 0.0) > 0.02
	output_bar.value = out
	output_bar.modulate = Color(1.0, 0.35, 0.3) if clipped else Color(1, 1, 1)
	var device: String = s.get("device_name", "")
	live.text = "%s: sending %3.0f %% of the base's peak (asked for %3.0f %%), %.1f N·m at the rack; clipping %3.0f %% of the last second" % [
		device if device != "" else "No force-feedback wheel open",
		out * 100.0, s.get("ffb_requested", 0.0) * 100.0, s.get("ffb_filtered_nm", 0.0),
		s.get("clip_fraction", 0.0) * 100.0]
