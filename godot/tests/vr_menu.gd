# SPDX-License-Identifier: Apache-2.0
# D-183: menus in VR and with a wheel's buttons alone. A simulated wheel
# with menu buttons bound drives the pause menu after it has been carried
# into the VR menu panel: down moves the focus, select opens a page, back
# closes it and then resumes. Without a headset VR does not start (the
# caller keeps the menus on the screen). No real device is opened.
#   godot --headless --path godot --script res://tests/vr_menu.gd
extends SceneTree

const InputReader := preload("res://scripts/input_reader.gd")
const Vr := preload("res://scripts/vr.gd")
const PauseMenu := preload("res://scripts/pause_menu.gd")
const FfbPage := preload("res://scripts/ffb_page.gd")
const LiveInputs := preload("res://scripts/live_inputs.gd")
const Garage := preload("res://scripts/garage.gd")


# Settings that are never written to disk.
class FakeSettings extends RefCounted:
	var ffb := {}

	func set_ffb(preset: String, name: String, value: float) -> void:
		ffb[preset + "/" + name] = value

	func save() -> void:
		pass

	func get_value(_key: String):
		return null

	func get_setup(_car: String, _track: String) -> String:
		return ""


class FakeDevices extends InputReader.DeviceSource:
	var held: Array = []

	func connected() -> Array:
		return [0]

	func guid(_id: int) -> String:
		return "0300cccc00000000wheel0000000000"

	func name(_id: int) -> String:
		return "Test wheel"

	func known_gamepad(_id: int) -> bool:
		return false

	func axis(_id: int, _a: int) -> float:
		return 0.0

	func button(_id: int, b: int) -> bool:
		return b in held


var failures: Array = []


func _check(ok: bool, what: String) -> void:
	print(("ok    " if ok else "FAIL  ") + what)
	if not ok:
		failures.append(what)


func _initialize() -> void:
	_run.call_deferred()


# Presses and releases wheel button `b`, a frame each.
func _tap(fake: FakeDevices, b: int) -> void:
	fake.held = [b]
	await process_frame
	await process_frame
	fake.held = []
	await process_frame
	await process_frame


func _run() -> void:
	var fake := FakeDevices.new()
	var r: Node = InputReader.new()
	root.add_child(r)  # its _ready loads the defaults and the user's config, reset below
	for m in r.axes.values() + r.buttons.values():
		r.bind(m, -1)
	for d in r.direct.values():
		d.device = ""
	r.devices = fake
	var map := {"pause_menu": 9, "menu_down": 1, "menu_select": 2, "menu_back": 3}
	for action in map:
		r.bind(r.buttons[action], 0)
		r.buttons[action].button = map[action]
	r.use_direct = true
	r.direct["menu_down"].device = "test-wheel"
	_check(r.direct_map().buttons.is_empty(), "menu buttons are not sent to the core")
	r.direct["menu_down"].device = ""
	var pauses := [0]
	r.pause_pressed.connect(func() -> void: pauses[0] += 1)

	var vr: Node3D = Vr.new()
	root.add_child(vr)
	_check(not vr.start(), "without a headset VR does not start, so menus stay on the screen")

	var menu = PauseMenu.new()
	root.add_child(menu)
	vr.carry_overlay(menu)
	await process_frame
	_check(menu.get_parent() == vr.menu_view and vr.menu_open(), "the pause menu is carried into the VR panel")

	await _tap(fake, 9)
	_check(pauses[0] == 1, "the bound Pause button: %d press(es) seen" % pauses[0])
	fake.held = [9]
	for i in 5:
		await process_frame
	fake.held = []
	_check(pauses[0] == 2, "held down it counts once: %d" % pauses[0])

	var focused: Control = vr.menu_view.gui_get_focus_owner()
	_check(focused != null and focused.text == "Resume", "focus starts on Resume: %s" % [focused.text if focused else "none"])
	await _tap(fake, 1)
	focused = vr.menu_view.gui_get_focus_owner()
	_check(focused != null and focused.text == "Force feedback", "Menu down moves the focus: %s" % [focused.text if focused else "none"])

	var opened := [0]
	var resumed := [0]
	menu.ffb_requested.connect(func() -> void:
		opened[0] += 1
		var page := CanvasLayer.new()
		root.add_child(page)
		vr.carry_overlay(page)
		menu.open_page(page, func() -> void:
			page.queue_free()
			menu.page_closed()))
	menu.resume_requested.connect(func() -> void: resumed[0] += 1)
	await _tap(fake, 2)
	_check(opened[0] == 1 and not menu.visible and menu.page != null, "Menu select opens the page; the menu hides under it")
	await _tap(fake, 3)
	_check(menu.page == null and menu.visible and resumed[0] == 0, "Menu back closes the page, not the menu")
	await _tap(fake, 3)
	_check(resumed[0] == 1, "Menu back again resumes")

	# The real pages, in the panel, on the core with no device open.
	if ClassDB.class_exists("SimBridge"):
		var sim = ClassDB.instantiate("SimBridge")
		_check(sim.set_data_dir(ProjectSettings.globalize_path("res://").path_join("../data").simplify_path()), "core data found")
		var store := FakeSettings.new()
		sim.ffb_load_preset("generic_wheel")
		var ffb = FfbPage.new()
		ffb.setup(sim, store)
		root.add_child(ffb)
		vr.carry_overlay(ffb)
		await process_frame
		await process_frame
		var gain_before: float = sim.ffb_config().get("gain", -1.0)
		focused = vr.menu_view.gui_get_focus_owner()
		_check(focused is HSlider, "the force-feedback page starts on its first slider")
		var right := InputEventAction.new()
		right.action = "ui_right"
		right.pressed = true
		root.push_input(right)
		await process_frame
		var gain_after: float = sim.ffb_config().get("gain", -1.0)
		_check(gain_after > gain_before and store.ffb.size() == 1, "right on it raises the gain at once: %.2f -> %.2f" % [gain_before, gain_after])
		_check(ffb.live.text.contains("% of the base's peak"), "it shows the live strength: " + ffb.live.text)
		ffb.queue_free()
		var inputs = LiveInputs.new()
		inputs.setup(r)
		root.add_child(inputs)
		vr.carry_overlay(inputs)
		await process_frame
		_check(inputs.labels.has(0), "live inputs lists the wheel")
		inputs.queue_free()
		var garage = Garage.new()
		garage.setup(sim, store, "hatch_tern_gt", "harrow_drift_park")
		root.add_child(garage)
		vr.carry_overlay(garage)
		await process_frame
		await process_frame
		_check(vr.menu_view.gui_get_focus_owner() != null and garage.sliders.size() > 0, "the garage opens in the panel with %d settings" % garage.sliders.size())
		garage.queue_free()
		# D-185: the bent corners, in words, for the garage and the HUD.
		var bent: PackedStringArray = Garage.alignment_lines({
			"alignment_toe_deg": PackedFloat64Array([1.47, 0.0, -1.78, 0.0]),
			"alignment_camber_deg": PackedFloat64Array([2.01, 0.0, 2.47, 0.0])})
		_check(bent.size() == 2 and bent[0].begins_with("Front left: toe +1.47° (in)") and bent[1].contains("toe -1.78° (out)"),
			"bent corners in words: %s" % [bent])
	else:
		print("skip  pages: the simulation library is not built")

	menu.queue_free()
	await process_frame
	await process_frame
	_check(not vr.menu_open(), "the panel hides when the menu is gone")
	print("vr menu: " + ("PASS" if failures.is_empty() else "FAIL (%d)" % failures.size()))
	quit(0 if failures.is_empty() else 1)
