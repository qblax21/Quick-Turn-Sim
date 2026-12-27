# SPDX-License-Identifier: Apache-2.0
# Reads keyboard, gamepad and wheel input and turns it into the values the
# simulation expects. Mapping and calibration are stored in user://input.cfg.
# This is input handling only; nothing here affects how the car behaves
# beyond the values it sends.
extends Node

const CONFIG_PATH := "user://input.cfg"
const AXIS_ACTIONS := ["steer", "throttle", "brake", "clutch", "handbrake"]
const BUTTON_ACTIONS := ["shift_up", "shift_down", "reset", "handbrake_button", "starter",
	"bias_forward", "bias_rearward",
	"gear_1", "gear_2", "gear_3", "gear_4", "gear_5", "gear_6", "gear_r",
	"pause_menu", "menu_up", "menu_down", "menu_left", "menu_right", "menu_select", "menu_back",
	"save_point", "restore_point"]
# Menu buttons (D-183): read here, not by the core, and turned into Godot's
# own ui actions, so a wheel's buttons move through every menu and page
# (and the VR panel, which takes the same events). A gamepad's D-pad, A and
# B already do this through Godot's default ui actions.
const MENU_UI := {"menu_up": "ui_up", "menu_down": "ui_down", "menu_left": "ui_left",
	"menu_right": "ui_right", "menu_select": "ui_accept", "menu_back": "ui_cancel"}
const GEAR_GATES := {"gear_1": 1, "gear_2": 2, "gear_3": 3, "gear_4": 4, "gear_5": 5, "gear_6": 6, "gear_r": -1}
# Gear request meaning "no lever position": sequential shifting.
const NO_GEAR := -128

# The bound Pause button was pressed (D-183).
signal pause_pressed
# A bound Save point or Restore point button was pressed (D-202).
signal point_pressed(action)

# Bit values defined by the simulation core (qts_core::input::buttons).
const BUTTON_SHIFT_UP := 1
const BUTTON_SHIFT_DOWN := 2
const BUTTON_RESET := 4
const BUTTON_STARTER := 8
const BUTTON_BIAS_FORWARD := 16
const BUTTON_BIAS_REARWARD := 32

# Each axis mapping: device (-1 = unmapped), axis index, calibrated minimum,
# centre and maximum of the raw value, and whether to flip it.
var axes := {}
# Each button mapping: device (-1 = unmapped) and button index.
var buttons := {}
# The same controls read straight from the device on the physics thread:
# device id ("" = not mapped), axis or button index, and calibration in the
# device's raw units (-1..1). These take over from the mappings above while
# driving when `use_direct` is on; the mappings above are still read so the
# core can measure how much later they arrive.
var direct := {}
var use_direct := true
# "sequential" (up and down) or "h_pattern" (a shifter with a gate per gear).
var shift_mode := "sequential"
var keyboard_steer := 0.0
# The core, for matching the wheel's rotation to the car; set by main.
var sim_bridge = null
var keyboard_throttle := 0.0
# Gamepad tuning (D-159). The car's geometry for speed-sensitive steering,
# set by main when a session starts; empty without one.
var pad_car := {}
var pad_speed_steer := true
# Stick deadzone and curve: the D-085 values, kept.
const PAD_DEADZONE := 0.08
const PAD_CURVE := 1.6
# Triggers: dead at rest and full before the stop, as worn triggers rarely
# read exactly 0 or 1. UNVERIFIED, this project's own.
const PAD_TRIGGER_DEAD := 0.04
# Full stick at speed asks for the road-wheel angle that turns the car at
# about this lateral acceleration plus a peak front slip angle, so the
# whole stick travel is usable instead of the first few millimetres.
# From the steady-state turn: road angle = wheelbase * a_lat / v^2 + slip.
# UNVERIFIED, this project's own estimates for road tyres.
const PAD_LIMIT_LAT_M_S2 := 9.0
const PAD_LIMIT_SLIP_RAD := 0.12
var keyboard_brake := 0.0


func _ready() -> void:
	for action in AXIS_ACTIONS:
		axes[action] = {"device": -1, "axis": 0, "min": -1.0, "center": 0.0, "max": 1.0, "invert": false,
			"deadzone_low": 0.0, "deadzone_high": 0.0, "curve": 1.0, "limit": 1.0, "guid": "", "slot": 0}
	for action in BUTTON_ACTIONS:
		buttons[action] = {"device": -1, "button": 0, "guid": "", "slot": 0}
	for action in AXIS_ACTIONS:
		direct[action] = {"device": "", "axis": 0, "min": -1.0, "center": 0.0, "max": 1.0, "invert": false,
			"deadzone_low": 0.0, "deadzone_high": 0.0, "curve": 1.0, "limit": 1.0}
	for action in BUTTON_ACTIONS:
		direct[action] = {"device": "", "button": 0}
	load_config()


# Menu buttons held last frame.
var menu_held := {}


# Turns the bound menu buttons into presses of Godot's ui actions, on the
# press only; holding one does not repeat.
func _process(_delta: float) -> void:
	_begin_scan()
	for action in MENU_UI.keys() + ["pause_menu", "save_point", "restore_point"]:
		var down := buttons.has(action) and _button(action)
		if down and not menu_held.get(action, false):
			if action == "pause_menu":
				pause_pressed.emit()
			elif action == "save_point" or action == "restore_point":
				point_pressed.emit(action)
			else:
				for pressed in [true, false]:
					var e := InputEventAction.new()
					e.action = MENU_UI[action]
					e.pressed = pressed
					Input.parse_input_event(e)
		menu_held[action] = down
	_scan = {}


func load_config() -> void:
	var cfg := ConfigFile.new()
	if cfg.load(CONFIG_PATH) != OK:
		return
	for action in AXIS_ACTIONS:
		for key in axes[action].keys():
			axes[action][key] = cfg.get_value("axis_" + action, key, axes[action][key])
	for action in BUTTON_ACTIONS:
		for key in buttons[action].keys():
			buttons[action][key] = cfg.get_value("button_" + action, key, buttons[action][key])
	for action in direct.keys():
		for key in direct[action].keys():
			direct[action][key] = cfg.get_value("direct_" + action, key, direct[action][key])
	use_direct = cfg.get_value("input", "use_direct", true)
	shift_mode = cfg.get_value("input", "shift_mode", "sequential")
	pad_guid = cfg.get_value("input", "pad_guid", "")


func save_config() -> void:
	var cfg := ConfigFile.new()
	for action in AXIS_ACTIONS:
		for key in axes[action].keys():
			cfg.set_value("axis_" + action, key, axes[action][key])
	for action in BUTTON_ACTIONS:
		for key in buttons[action].keys():
			cfg.set_value("button_" + action, key, buttons[action][key])
	for action in direct.keys():
		for key in direct[action].keys():
			cfg.set_value("direct_" + action, key, direct[action][key])
	cfg.set_value("input", "use_direct", use_direct)
	cfg.set_value("input", "shift_mode", shift_mode)
	cfg.set_value("input", "pad_guid", pad_guid)
	cfg.save(CONFIG_PATH)


func has_direct(action: String) -> bool:
	return direct.has(action) and direct[action].device != ""


# The controls to read on the physics thread, in the form the core takes.
func direct_map() -> Dictionary:
	var out := {"axes": [], "buttons": []}
	if not use_direct:
		return out
	for action in direct.keys():
		var m: Dictionary = direct[action]
		if m.device == "":
			continue
		# Menu buttons are read here (D-183), not by the core.
		if action == "pause_menu" or MENU_UI.has(action) or action == "save_point" or action == "restore_point":
			continue
		# Shifter gates only in H-pattern mode.
		if GEAR_GATES.has(action) and shift_mode != "h_pattern":
			continue
		var entry := m.duplicate()
		entry["action"] = action
		if m.has("axis"):
			out.axes.append(entry)
		else:
			out.buttons.append(entry)
	return out


# Calibrated value of a directly read axis from a raw device value, the
# same arithmetic as the core uses.
func direct_calibrated(action: String, raw: float) -> float:
	var m: Dictionary = direct[action]
	var value := 0.0
	if action == "steer":
		if raw >= m.center:
			value = (raw - m.center) / maxf(m.max - m.center, 0.001)
		else:
			value = (raw - m.center) / maxf(m.center - m.min, 0.001)
		value = clampf(value, -1.0, 1.0)
		return -value if m.invert else value
	value = clampf((raw - m.min) / maxf(m.max - m.min, 0.001), 0.0, 1.0)
	return shape_pedal(1.0 - value if m.invert else value, m)


# Pedal deadzones and curve, the same arithmetic as the core's PedalShape
# (D-085): travel inside the low deadzone reads zero, inside the high one
# full, and the rest is raised to the curve's power.
static func shape_pedal(travel: float, m: Dictionary) -> float:
	var lo := clampf(m.get("deadzone_low", 0.0), 0.0, 0.45)
	var hi := clampf(m.get("deadzone_high", 0.0), 0.0, 0.45)
	var x := clampf((travel - lo) / maxf(1.0 - lo - hi, 0.05), 0.0, 1.0)
	var curve := clampf(m.get("curve", 1.0), 0.2, 5.0)
	# Brake force limit (D-151): the floor of the pedal asks for this share.
	var limit := clampf(m.get("limit", 1.0), 0.3, 1.0)
	if curve == 1.0 or x == 0.0:
		return x * limit
	return pow(x, curve) * limit


# A file-name-safe key for a device's profile.
static func profile_key(device_name: String) -> String:
	var key := ""
	for c in device_name.to_lower():
		key += c if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") else "_"
	return key.strip_edges().left(60)


# Saves the current mappings as the profile of a device (D-085), with any
# extra values (force feedback) the caller adds.
func save_profile(device_name: String, extra: Dictionary) -> String:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("user://input_profiles"))
	var path := "user://input_profiles/%s.cfg" % profile_key(device_name)
	var cfg := ConfigFile.new()
	cfg.set_value("profile", "device_name", device_name)
	for action in direct.keys():
		for key in direct[action].keys():
			cfg.set_value("direct_" + action, key, direct[action][key])
	for key in extra.keys():
		cfg.set_value("extra", key, extra[key])
	cfg.save(path)
	return path


# Loads a device's profile into the mappings; returns its extra values, or
# an empty dictionary if there is none.
func load_profile(device_name: String) -> Dictionary:
	var cfg := ConfigFile.new()
	if cfg.load("user://input_profiles/%s.cfg" % profile_key(device_name)) != OK:
		return {}
	for action in direct.keys():
		for key in direct[action].keys():
			direct[action][key] = cfg.get_value("direct_" + action, key, direct[action][key])
	use_direct = true
	var extra := {"found": true}
	if cfg.has_section("extra"):
		for key in cfg.get_section_keys("extra"):
			extra[key] = cfg.get_value("extra", key)
	return extra


func is_mapped(action: String) -> bool:
	return _bound_device(axes[action]) >= 0


# Raw value of a mapped axis, or 0 if unmapped or its device is missing.
func raw_axis(action: String) -> float:
	var id := _bound_device(axes[action])
	if id < 0:
		return 0.0
	return devices.axis(id, axes[action].axis)


# Calibrated steering in -1..1, positive to the RIGHT as devices report it.
func _calibrated_centered(action: String) -> float:
	var m: Dictionary = axes[action]
	var raw := raw_axis(action)
	var value := 0.0
	if raw >= m.center:
		value = (raw - m.center) / maxf(m.max - m.center, 0.001)
	else:
		value = (raw - m.center) / maxf(m.center - m.min, 0.001)
	value = clampf(value, -1.0, 1.0)
	return -value if m.invert else value


# Calibrated pedal in 0..1.
func _calibrated_pedal(action: String) -> float:
	var m: Dictionary = axes[action]
	# D-173: every axis at exactly 0 is a device with no data (a base asleep
	# or its pedals unplugged); a real pedal at rest sits at one end. Read
	# its pedals as released, not wherever 0 falls in their calibration.
	var id := _bound_device(m)
	if id >= 0 and _no_data(id):
		silent = true
		return 0.0
	var value := clampf((raw_axis(action) - m.min) / maxf(m.max - m.min, 0.001), 0.0, 1.0)
	return shape_pedal(1.0 - value if m.invert else value, m)


func _button(action: String) -> bool:
	var id := _bound_device(buttons[action])
	return id >= 0 and devices.button(id, buttons[action].button)


# A trigger with its dead ends taken off (D-159).
static func _trigger(v: float) -> float:
	return clampf((v - PAD_TRIGGER_DEAD) / (1.0 - 2.0 * PAD_TRIGGER_DEAD), 0.0, 1.0)


# The share of full lock the stick reaches at the car's speed (D-159): 1
# when slow, down to the angle near the grip limit when fast.
func pad_steer_limit() -> float:
	if not pad_speed_steer or pad_car.is_empty() or sim_bridge == null or not sim_bridge.is_running():
		return 1.0
	return steer_limit_at(sim_bridge.hud().get("speed", 0.0), pad_car)


static func steer_limit_at(speed: float, car: Dictionary) -> float:
	var lock: float = car.get("max_steering_wheel_angle", 0.0) / maxf(car.get("steering_ratio", 1.0), 0.01)
	if lock <= 0.0:
		return 1.0
	var v := maxf(speed, 1.0)
	var angle: float = car.get("wheelbase", 2.5) * PAD_LIMIT_LAT_M_S2 / (v * v) + PAD_LIMIT_SLIP_RAD
	return clampf(angle / lock, 0.1, 1.0)


# Where devices are read from: Godot's Input, or a stand-in in the tests.
class DeviceSource:
	func connected() -> Array:
		return Input.get_connected_joypads()

	func guid(id: int) -> String:
		return Input.get_joy_guid(id)

	func name(id: int) -> String:
		return Input.get_joy_name(id)

	func known_gamepad(id: int) -> bool:
		return Input.is_joy_known(id)

	func axis(id: int, a: int) -> float:
		return Input.get_joy_axis(id, a)

	func button(id: int, b: int) -> bool:
		return Input.is_joy_button_pressed(id, b)


var devices := DeviceSource.new()
# The gamepad used for the fallback controls, by GUID (D-171). Empty until
# one is picked: then the first connected device that Godot knows as a
# gamepad and that carries no assigned control.
var pad_guid := ""


# The device a mapping is bound to, found by its GUID (D-171): -1 when that
# device is not connected. Godot's device numbers change with the order
# devices are plugged in, so the number alone is not trusted; a mapping
# saved before D-171 takes the GUID of the device it names, once.
func _bound_device(m: Dictionary) -> int:
	if m.device < 0:
		return -1
	var ids: Array = _ids()
	if m.get("guid", "") == "":
		if not m.device in ids:
			return -1
		m["guid"] = _guid_of(m.device)
		m["slot"] = _slot_of(m.device)
		return m.device
	var nth := 0
	for id in ids:
		if _guid_of(id) == m.guid:
			if nth == int(m.get("slot", 0)):
				m.device = id
				return id
			nth += 1
	return -1


# Set by read() when a bound pedal's device reported no data (D-173).
var silent := false


func _no_data(id: int) -> bool:
	for a in range(JOY_AXIS_SDL_MAX):
		if devices.axis(id, a) != 0.0:
			return false
	return true


# Which of the devices with the same GUID this one is (two of one model).
func _slot_of(id: int) -> int:
	var nth := 0
	for other in _ids():
		if other == id:
			return nth
		if _guid_of(other) == _guid_of(id):
			nth += 1
	return 0


# Binds a mapping to device `id`, by its GUID.
func bind(m: Dictionary, id: int) -> void:
	m.device = id
	m["guid"] = _guid_of(id) if id >= 0 else ""
	m["slot"] = _slot_of(id) if id >= 0 else 0
	m["name"] = devices.name(id) if id >= 0 else ""


# True if a mapping is bound to a device, connected or not (D-182).
func _bound(m: Dictionary) -> bool:
	return m.device >= 0 or m.get("guid", "") != ""


# Set by read() when a control is bound to a device that is not connected:
# its pedals read 0 and its buttons up, never another device's (D-182).
var missing := false
# Bound devices (by GUID and slot) seen connected since reset_session():
# only those count as missing when gone. One absent from the start leaves
# its controls to the keyboard and gamepad, as before.
var seen_present := {}


func reset_session() -> void:
	seen_present = {}


func _key(m: Dictionary) -> String:
	return "%s/%d" % [m.get("guid", ""), int(m.get("slot", 0))]


# The devices the controls are bound to (D-182), one entry each:
# {"key": GUID and slot, "name", "present", "pedal": a pedal is bound to
# it, "silent": present, a pedal is bound to it and every axis reads 0}.
# Only pedal devices can be silent: a lone wheel at rest may read 0.
func device_report() -> Dictionary:
	_begin_scan()
	var seen := {}
	for action in axes:
		_report_one(seen, axes[action], action in PEDALS)
	for action in buttons:
		_report_one(seen, buttons[action], false)
	_scan = {}
	return {"devices": seen.values()}


const PEDALS := ["throttle", "brake", "clutch", "handbrake"]


func _report_one(seen: Dictionary, m: Dictionary, pedal: bool) -> void:
	if not _bound(m):
		return
	var key := _key(m)
	var id := _bound_device(m)
	if id >= 0:
		seen_present[key] = true
		if m.get("name", "") == "":
			m["name"] = devices.name(id)
	elif not seen_present.has(key):
		return
	if not seen.has(key):
		var name: String = m.get("name", "")
		if name == "" and id >= 0:
			name = devices.name(id)
		seen[key] = {"key": key, "name": name if name != "" else "a bound device", "present": id >= 0, "pedal": false, "silent": false}
	if pedal:
		seen[key].pedal = true
		seen[key].silent = id >= 0 and _no_data(id)


# The GUIDs of devices that carry an assigned control.
func _bound_guids() -> Dictionary:
	var out := {}
	for m in axes.values() + buttons.values():
		if m.device >= 0 and m.get("guid", "") != "":
			out[m.guid] = true
	return out


# The gamepad for the fallback controls (D-171): only the device bound as
# the gamepad, never any other attached device. A wheel, pedal set, shifter
# or button box is not a gamepad, and before D-171 the first device of any
# kind was read as one, so a pedal or button box drove the throttle and
# shifted up.
func _first_gamepad() -> int:
	var ids: Array = _ids()
	if pad_guid == "":
		var bound := _bound_guids()
		for id in ids:
			if devices.known_gamepad(id) and not bound.has(_guid_of(id)):
				pad_guid = _guid_of(id)
				break
	if pad_guid == "":
		return -1
	for id in ids:
		if _guid_of(id) == pad_guid:
			return id
	return -1


# Returns steer (-1 right .. 1 left), pedals (0..1) and the button bit field.
# The connected devices and their GUIDs, listed once per pass over the
# bindings (read, device_report, the menu buttons) instead of once per
# binding (D-186: that lookup cost about 0.07 ms a frame each pass).
# Empty outside a pass, so a test that swaps devices between calls sees
# the change.
var _scan := {}


func _begin_scan() -> void:
	var ids: Array = devices.connected()
	var guids := {}
	for id in ids:
		guids[id] = devices.guid(id)
	_scan = {"ids": ids, "guids": guids}


func _ids() -> Array:
	return _scan.ids if not _scan.is_empty() else devices.connected()


func _guid_of(id: int) -> String:
	if not _scan.is_empty() and _scan.guids.has(id):
		return _scan.guids[id]
	return devices.guid(id)


func read(delta: float) -> Dictionary:
	_begin_scan()
	var out := _read(delta)
	_scan = {}
	return out


func _read(delta: float) -> Dictionary:
	silent = false
	missing = false
	var pad := _first_gamepad()

	# Keyboard, eased so a key press is not a step input.
	var key_left := Input.is_physical_key_pressed(KEY_A) or Input.is_physical_key_pressed(KEY_LEFT)
	var key_right := Input.is_physical_key_pressed(KEY_D) or Input.is_physical_key_pressed(KEY_RIGHT)
	var key_gas := Input.is_physical_key_pressed(KEY_W) or Input.is_physical_key_pressed(KEY_UP)
	var key_brake := Input.is_physical_key_pressed(KEY_S) or Input.is_physical_key_pressed(KEY_DOWN)
	var steer_target := (1.0 if key_left else 0.0) - (1.0 if key_right else 0.0)
	var steer_rate := 1.6 if steer_target != 0.0 else 3.0
	keyboard_steer = move_toward(keyboard_steer, steer_target * 0.6, steer_rate * delta)
	keyboard_throttle = move_toward(keyboard_throttle, 1.0 if key_gas else 0.0, 4.0 * delta)
	keyboard_brake = move_toward(keyboard_brake, 1.0 if key_brake else 0.0, 6.0 * delta)

	var steer := keyboard_steer
	var throttle := keyboard_throttle
	var brake := keyboard_brake
	var clutch := 1.0 if Input.is_physical_key_pressed(KEY_SHIFT) else 0.0
	var handbrake := 1.0 if Input.is_physical_key_pressed(KEY_SPACE) else 0.0

	# Mapped wheel or controller axes take over from the keyboard.
	if is_mapped("steer"):
		# A wheel: one degree turned is one degree of the car's wheel.
		steer = -_calibrated_centered("steer")
		if sim_bridge != null:
			steer = sim_bridge.matched_steer(steer)
	elif pad >= 0:
		var x := devices.axis(pad, JOY_AXIS_LEFT_X)
		if absf(x) > PAD_DEADZONE:
			steer = -signf(x) * pow((absf(x) - PAD_DEADZONE) / (1.0 - PAD_DEADZONE), PAD_CURVE)
			steer *= pad_steer_limit()
	# D-182: a control bound to a missing device reads 0, never the keyboard
	# or the gamepad: the session pauses for it, and nothing it held, nor
	# anything else, may press the pedals meanwhile.
	for action in AXIS_ACTIONS:
		var m: Dictionary = axes[action]
		if not _bound(m):
			continue
		if is_mapped(action):
			seen_present[_key(m)] = true
		elif seen_present.has(_key(m)):
			missing = true
	if missing:
		return {"steer": 0.0, "throttle": 0.0, "brake": 0.0, "clutch": 0.0, "handbrake": 0.0, "buttons": 0, "gear": NO_GEAR}
	if is_mapped("throttle"):
		throttle = _calibrated_pedal("throttle")
	elif pad >= 0:
		throttle = maxf(throttle, _trigger(devices.axis(pad, JOY_AXIS_TRIGGER_RIGHT)))
	if is_mapped("brake"):
		brake = _calibrated_pedal("brake")
	elif pad >= 0:
		brake = maxf(brake, _trigger(devices.axis(pad, JOY_AXIS_TRIGGER_LEFT)))
	if is_mapped("clutch"):
		clutch = _calibrated_pedal("clutch")
	if is_mapped("handbrake"):
		handbrake = _calibrated_pedal("handbrake")
	if _button("handbrake_button"):
		handbrake = 1.0

	var bits := 0
	var up := Input.is_physical_key_pressed(KEY_E) or Input.is_physical_key_pressed(KEY_PAGEUP) or _button("shift_up")
	var down := Input.is_physical_key_pressed(KEY_Q) or Input.is_physical_key_pressed(KEY_PAGEDOWN) or _button("shift_down")
	var reset := Input.is_physical_key_pressed(KEY_R) or _button("reset")
	if pad >= 0 and buttons["shift_up"].device < 0:
		up = up or devices.button(pad, JOY_BUTTON_RIGHT_SHOULDER)
		down = down or devices.button(pad, JOY_BUTTON_LEFT_SHOULDER)
		reset = reset or devices.button(pad, JOY_BUTTON_BACK)
		if devices.button(pad, JOY_BUTTON_A):
			handbrake = 1.0
	if up:
		bits |= BUTTON_SHIFT_UP
	if down:
		bits |= BUTTON_SHIFT_DOWN
	if reset:
		bits |= BUTTON_RESET
	if Input.is_physical_key_pressed(KEY_I) or _button("starter"):
		bits |= BUTTON_STARTER
	# Brake bias in the cockpit (D-151): a wheel button or , and .
	if Input.is_physical_key_pressed(KEY_PERIOD) or _button("bias_forward"):
		bits |= BUTTON_BIAS_FORWARD
	if Input.is_physical_key_pressed(KEY_COMMA) or _button("bias_rearward"):
		bits |= BUTTON_BIAS_REARWARD

	# H-pattern: the lever's gate, or neutral between gates.
	var gear := NO_GEAR
	if shift_mode == "h_pattern":
		var any_gate := false
		gear = 0
		for gate in GEAR_GATES:
			if buttons[gate].device >= 0:
				any_gate = true
				if _button(gate):
					gear = GEAR_GATES[gate]
		if not any_gate:
			gear = NO_GEAR

	return {
		"steer": clampf(steer, -1.0, 1.0),
		"throttle": clampf(throttle, 0.0, 1.0),
		"brake": clampf(brake, 0.0, 1.0),
		"clutch": clampf(clutch, 0.0, 1.0),
		"handbrake": clampf(handbrake, 0.0, 1.0),
		"buttons": bits,
		"gear": gear,
	}
