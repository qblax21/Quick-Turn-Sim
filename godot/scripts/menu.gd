# SPDX-License-Identifier: Apache-2.0
# Start menu: pick a car, a track, assists and a wheel, then drive.
extends CanvasLayer

signal drive_requested(car_id, track_id, auto_clutch, auto_shift, ffb_preset, device_id, direct_steering)
signal back_requested
# Drift school (D-169), for the drift car only.
signal drift_school_requested(car_id, ffb_preset, device_id, direct_steering)
# The blind force-feedback A/B test (D-201), for the CSL Elite presets.
signal ffb_ab_requested(ffb_preset, device_id, direct_steering)
signal input_delay_requested(ffb_preset, device_id, device_name)

var sim
var settings
var car_list: OptionButton
var school_button: Button
var ab_button: Button
var track_list: OptionButton
var preset_list: OptionButton
var device_list: OptionButton
var auto_clutch: CheckBox
var auto_shift: CheckBox
var direct_steering: CheckBox
var description: Label
var error_label: Label
var car_ids: PackedStringArray
var track_ids: PackedStringArray
var preset_ids: PackedStringArray
var device_ids: Array = []
const Garage := preload("res://scripts/garage.gd")
var setup_label: Label
# Changes made in the garage but not saved under a name, for this car and
# track only.
var unnamed := {}


func setup(bridge, store) -> void:
	sim = bridge
	settings = store


func _ready() -> void:
	# A full-screen container keeps the panel centred at any window size.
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
	title.text = "Choose car and track"
	title.add_theme_font_size_override("font_size", 28)
	box.add_child(title)
	# The demo (D-200): a free test drive of every car on every track.
	if OS.has_feature("demo"):
		var demo_note := Label.new()
		demo_note.text = "Demo: test-drive every car on every track in time trial. Your laps, settings and replays are kept apart from the full game's."
		demo_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		demo_note.add_theme_color_override("font_color", Color(1.0, 0.85, 0.4))
		box.add_child(demo_note)

	car_ids = sim.list_ids("cars")
	car_list = _add_choice(box, "Car", car_ids, "cars")
	track_ids = sim.list_ids("tracks")
	track_list = _add_choice(box, "Track", track_ids, "tracks")
	description = Label.new()
	description.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(description)
	_restore(car_list, car_ids, "menu/car")
	_restore(track_list, track_ids, "menu/track")
	car_list.item_selected.connect(func(_i: int) -> void:
		unnamed = {}
		_describe()
		_apply_setup())
	track_list.item_selected.connect(func(_i: int) -> void:
		unnamed = {}
		_describe()
		_apply_setup())
	var setup_row := HBoxContainer.new()
	setup_row.add_theme_constant_override("separation", 10)
	var setup_caption := Label.new()
	setup_caption.text = "Setup"
	setup_caption.custom_minimum_size = Vector2(190, 0)
	setup_row.add_child(setup_caption)
	setup_label = Label.new()
	setup_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	setup_row.add_child(setup_label)
	var garage_button := Button.new()
	garage_button.text = "Garage..."
	garage_button.pressed.connect(_open_garage)
	setup_row.add_child(garage_button)
	box.add_child(setup_row)

	auto_clutch = CheckBox.new()
	auto_clutch.text = "Automatic clutch"
	auto_clutch.button_pressed = settings.get_value("menu/auto_clutch")
	box.add_child(auto_clutch)
	auto_shift = CheckBox.new()
	auto_shift.text = "Automatic gears"
	auto_shift.button_pressed = settings.get_value("menu/auto_shift")
	box.add_child(auto_shift)
	var traction := CheckBox.new()
	traction.text = "Traction control"
	traction.button_pressed = settings.get_value("menu/traction_control")
	traction.toggled.connect(func(on: bool) -> void: settings.set_value("menu/traction_control", on))
	box.add_child(traction)
	var damage := CheckBox.new()
	damage.text = "Engine damage from over-revving"
	damage.button_pressed = settings.get_value("menu/engine_damage")
	damage.toggled.connect(func(on: bool) -> void: settings.set_value("menu/engine_damage", on))
	box.add_child(damage)
	var bend := CheckBox.new()
	bend.text = "Bent suspension from hard hits (drift tracks)"
	bend.tooltip_text = "A hard hit on a barrier or tree near a wheel knocks that corner's toe and camber out; it pulls the steering and shows in Car setup. Small taps are free. Restart the session to repair."
	bend.button_pressed = settings.get_value("menu/alignment_damage")
	bend.toggled.connect(func(on: bool) -> void: settings.set_value("menu/alignment_damage", on))
	box.add_child(bend)
	# A computer-driven car on the same track (D-122): no contact with yours.
	var computer := OptionButton.new()
	for item in ["None", "Opponent (starts beside you)", "Tandem lead (starts 10 m ahead)", "Tandem battle (you chase, then it chases you)"]:
		computer.add_item(item)
	computer.select(clampi(settings.get_value("menu/computer_car"), 0, 3))
	computer.item_selected.connect(func(i: int) -> void: settings.set_value("menu/computer_car", i))
	# The demo (D-190) is time trial and drift school: no computer car.
	if OS.has_feature("demo"):
		computer.select(0)
		settings.set_value("menu/computer_car", 0)
	else:
		_add_row(box, "Computer car", computer)

	box.add_child(HSeparator.new())
	preset_ids = sim.list_ids("ffb")
	preset_list = _add_choice(box, "Force-feedback preset", preset_ids, "ffb")
	_restore(preset_list, preset_ids, "menu/ffb_preset")
	device_list = OptionButton.new()
	_fill_devices(sim.ffb_devices())
	_add_row(box, "Wheel", device_list)
	direct_steering = CheckBox.new()
	direct_steering.text = "Read steering straight from the wheel at the physics rate (untested)"
	box.add_child(direct_steering)

	box.add_child(HSeparator.new())
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 12)
	box.add_child(buttons)
	var drive := Button.new()
	drive.text = "Drive"
	drive.custom_minimum_size = Vector2(160, 44)
	drive.pressed.connect(_on_drive)
	buttons.add_child(drive)
	# Drift school (D-169): shown only with the drift car selected (the
	# car with a safe drift baseline, D-127).
	school_button = Button.new()
	school_button.text = "Drift school"
	school_button.custom_minimum_size = Vector2(160, 44)
	school_button.pressed.connect(func() -> void:
		_apply_setup()
		drift_school_requested.emit(_selected(car_ids, car_list), _selected(preset_ids, preset_list),
			device_ids[device_list.selected], direct_steering.button_pressed))
	buttons.add_child(school_button)
	ab_button = Button.new()
	ab_button.text = "FFB A/B test"
	ab_button.tooltip_text = "A blind test of this force-feedback preset: six pairs of settings on a fixed route, about 8 minutes. Your picks and each run's clipping go to a file; the preset is put back after."
	ab_button.custom_minimum_size = Vector2(160, 44)
	ab_button.pressed.connect(func() -> void:
		_apply_setup()
		ffb_ab_requested.emit(_selected(preset_ids, preset_list), device_ids[device_list.selected], direct_steering.button_pressed))
	buttons.add_child(ab_button)
	# D-207: about two minutes timing both input paths on the wheel picked.
	if not OS.has_feature("demo"):
		var delay_button := Button.new()
		delay_button.text = "Input delay test"
		delay_button.tooltip_text = "About 2 minutes on the open test track: times the per-frame and physics-thread input paths on the wheel picked above and saves one file to send back."
		delay_button.custom_minimum_size = Vector2(160, 44)
		delay_button.pressed.connect(func() -> void:
			_apply_setup()
			input_delay_requested.emit(_selected(preset_ids, preset_list), device_ids[device_list.selected], device_list.get_item_text(device_list.selected)))
		buttons.add_child(delay_button)
	_show_ab()
	preset_list.item_selected.connect(func(_i: int) -> void: _show_ab())
	_show_school()
	car_list.item_selected.connect(func(_i: int) -> void: _show_school())
	var back := Button.new()
	back.text = "Back"
	back.custom_minimum_size = Vector2(120, 44)
	back.pressed.connect(func() -> void: back_requested.emit())
	buttons.add_child(back)
	drive.grab_focus.call_deferred()

	error_label = Label.new()
	error_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.4))
	error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	box.add_child(error_label)

	var keys := Label.new()
	keys.text = "Keyboard: W/S or arrows = pedals, A/D = steer, Space = handbrake, E/Q = shift, Shift = clutch, R = reset.\nWhile driving: Esc = pause menu, H = hide HUD, C = seat or chase camera, G = ghost of the best lap, M = mute sound, P = pause, F1 = tire and FFB overlay, F2 = telemetry, F3 = save replay so far, F4 = force-feedback meter ([ ] gain, ; ' minimum force, K gain for under 2% clipping), F5 = log the force feedback for the next lap."
	keys.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	keys.add_theme_font_size_override("font_size", 13)
	box.add_child(keys)
	_describe()
	_apply_setup()


# Hands the core the setup chosen for the selected car and track.
func _apply_setup() -> void:
	var car := _selected(car_ids, car_list)
	var track := _selected(track_ids, track_list)
	var shown := "car as delivered"
	if not unnamed.is_empty():
		sim.setup_use(car, "", unnamed)
		shown = "unnamed changes (not saved)"
	else:
		var chosen: String = settings.get_setup(car, track)
		var ok := false
		if chosen != "" and chosen in sim.setup_list(car, track):
			var loaded: Dictionary = sim.setup_load(car, track, chosen)
			ok = not loaded.is_empty() and sim.setup_use(car, chosen, loaded.values)
			if ok:
				shown = chosen
			else:
				error_label.text = "Setup \"%s\" could not be used: %s" % [chosen, sim.last_error()]
		if not ok:
			sim.setup_use(car, "", {})
	setup_label.text = shown


func _open_garage() -> void:
	var garage = Garage.new()
	garage.setup(sim, settings, _selected(car_ids, car_list), _selected(track_ids, track_list))
	garage.closed.connect(func(setup_name: String) -> void:
		unnamed = garage.values.duplicate() if setup_name == "unnamed" else {}
		garage.queue_free()
		_apply_setup())
	add_child(garage)


func _add_row(parent: Control, caption: String, control: Control) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = caption
	label.custom_minimum_size = Vector2(190, 0)
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	parent.add_child(row)


func _add_choice(parent: Control, caption: String, ids: PackedStringArray, kind: String) -> OptionButton:
	var list := OptionButton.new()
	for id in ids:
		var info: Dictionary = sim.describe(kind, id)
		list.add_item(info.get("name", id))
	_add_row(parent, caption, list)
	return list


# Selects the entry remembered from the last session, if it still exists.
func _restore(list: OptionButton, ids: PackedStringArray, key: String) -> void:
	var index := ids.find(settings.get_value(key))
	if index >= 0:
		list.select(index)


# Stores the current choices so the menu opens the same way next time.
func remember_choices() -> void:
	settings.set_value("menu/car", _selected(car_ids, car_list))
	settings.set_value("menu/track", _selected(track_ids, track_list))
	settings.set_value("menu/auto_clutch", auto_clutch.button_pressed)
	settings.set_value("menu/auto_shift", auto_shift.button_pressed)
	settings.set_value("menu/ffb_preset", _selected(preset_ids, preset_list))


func _selected(ids: PackedStringArray, list: OptionButton) -> String:
	return ids[list.selected] if list.selected >= 0 and list.selected < ids.size() else ""


func _describe() -> void:
	var car: Dictionary = sim.describe("cars", _selected(car_ids, car_list))
	var track: Dictionary = sim.describe("tracks", _selected(track_ids, track_list))
	description.text = "%s\n%s" % [car.get("description", ""), track.get("description", "")]


func show_error(message: String) -> void:
	error_label.text = message


func _show_ab() -> void:
	ab_button.visible = _selected(preset_ids, preset_list).begins_with("fanatec_csl_elite") and not OS.has_feature("demo")


# The device list (D-206) comes from a listing on a worker thread: the menu
# shows the last one at once and fills in the fresh one when it arrives,
# keeping the player's pick if it is still attached.
func _fill_devices(devices: Array) -> void:
	var kept: String = device_ids[device_list.selected] if device_ids.size() > device_list.selected and device_list.selected >= 0 else ""
	var picked := kept != ""
	device_list.clear()
	device_list.add_item("No force-feedback device")
	device_ids = [""]
	for device in devices:
		var suffix := "" if device.force_feedback else "  (no force feedback)"
		device_list.add_item("%s%s" % [device.name, suffix])
		device_ids.append(device.id)
		if picked and device.id == kept:
			device_list.select(device_ids.size() - 1)
		# Preselect the first wheel that supports force feedback.
		elif not picked and device.force_feedback and device_list.selected == 0:
			device_list.select(device_ids.size() - 1)
	device_list.disabled = false


var device_wait := 0.0


func _process(delta: float) -> void:
	if device_list == null or sim == null:
		return
	device_wait -= delta
	if device_wait > 0.0:
		return
	device_wait = 0.1
	if not sim.ffb_devices_pending() and not devices_filled:
		devices_filled = true
		# The listing that finished: read without starting another.
		_fill_devices(sim.ffb_devices_cached())


var devices_filled := false


func _show_school() -> void:
	school_button.visible = not sim.safe_drift_baseline(_selected(car_ids, car_list)).is_empty()


func _on_drive() -> void:
	_apply_setup()
	drive_requested.emit(
		_selected(car_ids, car_list),
		_selected(track_ids, track_list),
		auto_clutch.button_pressed,
		auto_shift.button_pressed,
		_selected(preset_ids, preset_list),
		device_ids[device_list.selected],
		direct_steering.button_pressed
	)
