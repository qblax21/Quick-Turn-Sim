# SPDX-License-Identifier: Apache-2.0
extends CanvasLayer
# The offline championship (D-139): four events against the computer, the
# standings, and the computer's pace, set by hand or matched to your best
# lap on each track. Points, timing and the pace table live in the core;
# this screen only shows them. Progress is saved on this computer.

signal start_requested(index: int, car_id: String, pace: float, note: String, mistakes: float)
signal back_requested

var sim
var settings
var last_result := ""
var car_ids: PackedStringArray
var car_list: OptionButton
var pace_slider: HSlider
var pace_label: Label
var match_box: CheckBox
# Difficulty (D-168): the computer's target as a share of my best lap.
var percent_slider: HSlider
var percent_label: Label
var pace_note: Label
var start_button: Button


func setup(bridge, store, result_text: String) -> void:
	sim = bridge
	settings = store
	last_result = result_text


func _ready() -> void:
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(640, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)

	var title := Label.new()
	title.text = "Championship"
	title.add_theme_font_size_override("font_size", 28)
	box.add_child(title)

	var state: Dictionary = sim.championship()
	var standings := Label.new()
	standings.text = "You %d points, computer %d points" % [state.player, state.computer]
	standings.add_theme_font_size_override("font_size", 20)
	box.add_child(standings)
	if last_result != "":
		var result := Label.new()
		result.text = last_result
		result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		box.add_child(result)

	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override("h_separation", 18)
	box.add_child(grid)
	for e in state.events:
		var name := Label.new()
		name.text = e.name + ("  (%d laps)" % e.laps if e.kind == "race" else "") + (("  (" + sim.describe("cars", e.car).get("name", e.car) + ")") if e.get("car", "") != "" else "")
		grid.add_child(name)
		var points := Label.new()
		points.text = "%d - %d" % [e.player_points, e.computer_points] if e.done else "-"
		grid.add_child(points)
		var summary := Label.new()
		summary.text = e.summary if e.done else "not run"
		grid.add_child(summary)

	box.add_child(HSeparator.new())
	car_ids = sim.championship_cars()
	car_list = OptionButton.new()
	for id in car_ids:
		car_list.add_item(sim.describe("cars", id).get("name", id))
	var saved: String = settings.get_value("menu/car")
	var at := car_ids.find(saved)
	car_list.select(maxi(at, 0))
	car_list.item_selected.connect(func(_i: int) -> void: _describe_pace())
	_row(box, "Car (yours and the computer's)", car_list)
	# Cars left out of the races are named, not silently missing (D-153).
	var left_out: Array[String] = []
	for id in sim.list_ids("cars"):
		if not car_ids.has(id):
			left_out.append(sim.describe("cars", id).get("name", id))
	if not left_out.is_empty():
		var not_yet := Label.new()
		not_yet.text = "Not raced yet: %s. The computer cannot yet lap it cleanly at every pace on both race tracks." % ", ".join(left_out)
		not_yet.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		not_yet.add_theme_font_size_override("font_size", 14)
		box.add_child(not_yet)

	match_box = CheckBox.new()
	match_box.text = "Match the computer's pace to my best lap on each track"
	match_box.button_pressed = settings.get_value("championship/match_best")
	match_box.toggled.connect(func(_on: bool) -> void: _describe_pace())
	box.add_child(match_box)
	var pace_row := HBoxContainer.new()
	pace_slider = HSlider.new()
	pace_slider.min_value = 0.3
	pace_slider.max_value = 1.0
	pace_slider.step = 0.01
	pace_slider.value = settings.get_value("championship/pace")
	pace_slider.custom_minimum_size = Vector2(260, 0)
	pace_slider.value_changed.connect(func(_v: float) -> void: _describe_pace())
	pace_row.add_child(pace_slider)
	pace_label = Label.new()
	pace_row.add_child(pace_label)
	_row(box, "Computer pace", pace_row)
	var percent_row := HBoxContainer.new()
	percent_slider = HSlider.new()
	percent_slider.min_value = 100.0
	percent_slider.max_value = 110.0
	percent_slider.step = 0.5
	percent_slider.value = settings.get_value("championship/percent")
	percent_slider.custom_minimum_size = Vector2(260, 0)
	percent_slider.value_changed.connect(func(_v: float) -> void: _describe_pace())
	percent_row.add_child(percent_slider)
	percent_label = Label.new()
	percent_row.add_child(percent_label)
	_row(box, "Difficulty: % of my best lap", percent_row)
	pace_note = Label.new()
	pace_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	pace_note.add_theme_font_size_override("font_size", 14)
	box.add_child(pace_note)

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 12)
	box.add_child(buttons)
	start_button = Button.new()
	start_button.custom_minimum_size = Vector2(220, 44)
	start_button.pressed.connect(_on_start)
	buttons.add_child(start_button)
	var reset := Button.new()
	reset.text = "Start over"
	reset.custom_minimum_size = Vector2(130, 44)
	reset.pressed.connect(func() -> void:
		sim.championship_reset()
		last_result = ""
		_rebuild())
	buttons.add_child(reset)
	var back := Button.new()
	back.text = "Back"
	back.custom_minimum_size = Vector2(110, 44)
	back.pressed.connect(func() -> void:
		_remember()
		back_requested.emit())
	buttons.add_child(back)

	var foot := Label.new()
	foot.text = "Points 25 and 18, 5 s added for each lap off the track limits, and the tandem a battle won on the higher chase score (a tie within 1 point runs again): the game's own values, not taken from a series."
	foot.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	foot.add_theme_font_size_override("font_size", 13)
	box.add_child(foot)

	if state.next < 0:
		start_button.text = "Championship complete"
		start_button.disabled = true
	else:
		start_button.text = "Start: " + state.events[state.next].name
	start_button.grab_focus.call_deferred()
	_describe_pace()


func _row(parent: Control, caption: String, control: Control) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var label := Label.new()
	label.text = caption
	label.custom_minimum_size = Vector2(230, 0)
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	parent.add_child(row)


func _rebuild() -> void:
	for c in get_children():
		c.queue_free()
	_ready()


func _car() -> String:
	return car_ids[car_list.selected] if car_list.selected >= 0 else ""


# The pace the next event will use, and where it came from.
func _pace() -> Array:
	var state: Dictionary = sim.championship()
	var manual := pace_slider.value
	if state.next < 0:
		return [manual, ""]
	var e: Dictionary = state.events[state.next]
	if e.kind != "race":
		return [0.85, "The tandem is a battle (you chase, then the computer chases you) at its fixed judging pace (0.85, D-137); the slider applies to the races."]
	if not match_box.button_pressed:
		return [manual, "Set by hand."]
	var best: float = sim.championship_best_lap(_car(), e.track)
	if best <= 0.0:
		return [manual, "No best lap of yours on this car and track yet, so the slider's pace is used. A clean race lap here sets one."]
	# Difficulty (D-168): a target of this share of my best, with human
	# mistakes that grow as it eases (none at 100 %).
	var fit: Dictionary = sim.ai_difficulty(_car(), e.track, best, percent_slider.value)
	if not fit.get("ok", false):
		return [manual, "No pace table for this car and track; the slider's pace is used."]
	var note := "Aiming at %.1f %% of your best lap, %s: %s, pace %.2f, with %s." % [
		percent_slider.value, _clock(best), _clock(fit.target), fit.pace,
		"no mistakes" if fit.mistakes <= 0.0 else "some human mistakes (%.0f %% of the most)" % (fit.mistakes * 100.0)]
	if fit.clamped:
		note += " That is outside what the pace table covers, so this is its nearest point."
	return [fit.pace, note, fit.mistakes]


func _describe_pace() -> void:
	var p := _pace()
	pace_label.text = "%.2f" % pace_slider.value
	percent_label.text = "%.1f %%" % percent_slider.value
	pace_note.text = p[1]


func _on_start() -> void:
	_remember()
	var state: Dictionary = sim.championship()
	if state.next < 0:
		return
	var p := _pace()
	# An event with its own car (D-146) is driven in it, whatever the list
	# says.
	var car: String = state.events[state.next].get("car", "")
	start_requested.emit(state.next, car if car != "" else _car(), p[0], p[1], p[2] if p.size() > 2 else 0.0)


func _remember() -> void:
	settings.set_value("menu/car", _car())
	settings.set_value("championship/pace", pace_slider.value)
	settings.set_value("championship/match_best", match_box.button_pressed)
	settings.set_value("championship/percent", percent_slider.value)
	settings.save()


static func _clock(s: float) -> String:
	return "%d:%06.3f" % [int(s / 60.0), fmod(s, 60.0)]
