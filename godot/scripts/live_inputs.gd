# SPDX-License-Identifier: Apache-2.0
# Live inputs per device (D-171): every attached controller with its GUID,
# what is assigned to it, and its axes and buttons as they move. Only the
# devices with an assigned control, and the one gamepad, are read while
# driving; this page shows which those are and lets you pick the gamepad.
extends CanvasLayer

signal closed

var reader
var list: VBoxContainer
var labels := {}  # device id -> Label
var shown_ids: Array = []


func setup(input_reader) -> void:
	reader = input_reader


func _ready() -> void:
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(760, 0)
	center.add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 24)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	margin.add_child(box)
	var title := Label.new()
	title.text = "Live inputs per device"
	title.add_theme_font_size_override("font_size", 22)
	box.add_child(title)
	var help := Label.new()
	help.text = "Only a device with an assigned control, or the one marked as the gamepad, is read while driving. Others are ignored."
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(help)
	list = VBoxContainer.new()
	box.add_child(list)
	var done := Button.new()
	done.text = "Back"
	done.custom_minimum_size = Vector2(160, 40)
	done.pressed.connect(func() -> void:
		reader.save_config()
		closed.emit())
	box.add_child(done)
	done.grab_focus.call_deferred()
	_rebuild()


func _rebuild() -> void:
	for child in list.get_children():
		child.queue_free()
	labels.clear()
	shown_ids = reader.devices.connected()
	if shown_ids.is_empty():
		var none := Label.new()
		none.text = "No controllers attached."
		list.add_child(none)
	for id in shown_ids:
		var row := VBoxContainer.new()
		list.add_child(row)
		var head := HBoxContainer.new()
		row.add_child(head)
		var name := Label.new()
		name.text = "%s   GUID %s" % [Input.get_joy_name(id), reader.devices.guid(id)]
		name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		head.add_child(name)
		if reader.devices.known_gamepad(id):
			var use := Button.new()
			use.text = "Use as gamepad"
			use.pressed.connect(func() -> void:
				reader.pad_guid = reader.devices.guid(id)
				_rebuild())
			head.add_child(use)
		var live := Label.new()
		live.add_theme_font_size_override("font_size", 13)
		row.add_child(live)
		labels[id] = live
		row.add_child(HSeparator.new())


# What is assigned to device `id`, in words.
func _assigned(id: int) -> String:
	var out: Array = []
	for action in reader.axes:
		if reader._bound_device(reader.axes[action]) == id:
			out.append(action)
	for action in reader.buttons:
		if reader._bound_device(reader.buttons[action]) == id:
			out.append(action)
	if reader._first_gamepad() == id:
		out.append("gamepad")
	return ", ".join(out) if out.size() > 0 else "nothing (ignored while driving)"


func _process(_delta: float) -> void:
	if reader.devices.connected() != shown_ids:
		_rebuild()
		return
	for id in labels:
		var axes: Array = []
		for a in range(JOY_AXIS_SDL_MAX):
			axes.append("%d:%+.2f" % [a, reader.devices.axis(id, a)])
		var pressed: Array = []
		for b in range(32):
			if reader.devices.button(id, b):
				pressed.append(str(b))
		labels[id].text = "Assigned: %s\nAxes  %s\nButtons pressed: %s" % [
			_assigned(id), "  ".join(axes), " ".join(pressed) if pressed.size() > 0 else "none"]
