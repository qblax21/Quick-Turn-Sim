# SPDX-License-Identifier: Apache-2.0
# Time-trial records (D-167): this computer's ten best laps for a car and
# track. Every counted lap driven alone is kept as a small record of its
# inputs if it is among them; Check re-simulates each one headless and
# marks it verified or rejected (a record whose inputs do not drive the
# time it claims). Display only; the core keeps and checks the records.
extends CanvasLayer

signal back_requested

var sim
var cars: PackedStringArray
var tracks: PackedStringArray
var car_list: OptionButton
var track_list: OptionButton
var table: Label
var refresh := 0.0


func setup(bridge) -> void:
	sim = bridge


func _ready() -> void:
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(620, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	margin.add_child(box)
	var title := Label.new()
	title.text = "Time-trial records"
	title.add_theme_font_size_override("font_size", 28)
	box.add_child(title)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	box.add_child(row)
	cars = sim.list_ids("cars")
	tracks = sim.list_ids("tracks")
	car_list = OptionButton.new()
	for id in cars:
		car_list.add_item(sim.describe("cars", id).get("name", id))
	track_list = OptionButton.new()
	for id in tracks:
		track_list.add_item(sim.describe("tracks", id).get("name", id))
	car_list.item_selected.connect(func(_i: int) -> void: _show())
	track_list.item_selected.connect(func(_i: int) -> void: _show())
	row.add_child(car_list)
	row.add_child(track_list)
	table = Label.new()
	table.add_theme_font_size_override("font_size", 16)
	box.add_child(table)
	var note := Label.new()
	note.text = "Each record holds the lap's inputs. Check re-simulates them and accepts the record only if every state hash and the lap time come out the same. Laps driven alone count; laps beside a computer car or driven by it do not."
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 13)
	box.add_child(note)
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 12)
	box.add_child(buttons)
	var check := Button.new()
	check.text = "Check records"
	check.pressed.connect(func() -> void:
		sim.trial_verify(_car(), _track())
		table.text += "\nchecking...")
	buttons.add_child(check)
	var back := Button.new()
	back.text = "Back"
	back.pressed.connect(func() -> void: back_requested.emit())
	buttons.add_child(back)
	back.grab_focus.call_deferred()
	_show()


func _car() -> String:
	return cars[maxi(car_list.selected, 0)] if not cars.is_empty() else ""


func _track() -> String:
	return tracks[maxi(track_list.selected, 0)] if not tracks.is_empty() else ""


func _show() -> void:
	var board: Array = sim.trial_board(_car(), _track())
	if board.is_empty():
		table.text = "No records yet for this car and track: drive a counted lap alone."
		return
	var lines: Array = []
	for i in board.size():
		var e: Dictionary = board[i]
		var status: String = ["rejected", "verified"][e.verified] if e.verified >= 0 else "not checked"
		lines.append("%2d.  %d:%06.3f   %5.1f KB   %s" % [i + 1, int(e.time / 60.0), fmod(e.time, 60.0), e.bytes / 1024.0, status])
	table.text = "\n".join(lines)


func _process(delta: float) -> void:
	# Checks finish on a thread of their own: pick up their results.
	refresh -= delta
	if refresh <= 0.0:
		refresh = 1.0
		_show()
