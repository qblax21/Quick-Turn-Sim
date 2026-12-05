# SPDX-License-Identifier: Apache-2.0
# D-171: controls are bound to one device by its GUID, and an attached
# device with nothing assigned to it is never read. Two simulated devices:
# a pedal set the throttle is assigned to, and a button box whose axis 5 sits
# at full and whose button 5 is held. Before D-171 the button box was read
# as a gamepad, so its axis 5 floored the throttle and its button 5 shifted
# up: the drift school car revving in 5th.
#   godot --headless --path godot --script res://tests/input_binding.gd
extends SceneTree

const InputReader := preload("res://scripts/input_reader.gd")


class FakeDevices extends InputReader.DeviceSource:
	# id -> {"guid", "gamepad", "axes": {axis: value}, "buttons": [held]}
	var table := {}

	func connected() -> Array:
		return table.keys()

	func guid(id: int) -> String:
		return table[id].guid if table.has(id) else ""

	func known_gamepad(id: int) -> bool:
		return table.has(id) and table[id].gamepad

	func axis(id: int, a: int) -> float:
		return table[id].axes.get(a, 0.0) if table.has(id) else 0.0

	func button(id: int, b: int) -> bool:
		return table.has(id) and b in table[id].buttons


var failures: Array = []


func _check(ok: bool, what: String) -> void:
	print(("ok    " if ok else "FAIL  ") + what)
	if not ok:
		failures.append(what)


func _initialize() -> void:
	_run.call_deferred()


func _reader(fake: FakeDevices) -> Node:
	var r: Node = InputReader.new()
	r._ready()  # default mappings; the user's saved config is reset below
	for m in r.axes.values() + r.buttons.values():
		r.bind(m, -1)
	r.use_direct = false
	r.pad_guid = ""
	r.devices = fake
	return r


func _run() -> void:
	var pedals := {"guid": "0300aaaa00000000pedal0000000000", "gamepad": false,
		"axes": {2: -1.0}, "buttons": []}
	var box := {"guid": "0300bbbb00000000boxbox000000000", "gamepad": false,
		"axes": {JOY_AXIS_TRIGGER_RIGHT: 1.0}, "buttons": [JOY_BUTTON_RIGHT_SHOULDER]}
	var fake := FakeDevices.new()
	fake.table = {0: box, 1: pedals}
	var r := _reader(fake)
	r.bind(r.axes["throttle"], 1)
	r.axes["throttle"].merge({"axis": 2, "min": -1.0, "center": 0.0, "max": 1.0, "invert": false,
		"deadzone_low": 0.0, "deadzone_high": 0.0, "curve": 1.0, "limit": 1.0}, true)

	var out: Dictionary = r.read(0.016)
	_check(is_zero_approx(out.throttle), "pedal at rest: throttle %.2f, the box's axis 5 ignored" % out.throttle)
	_check(out.buttons & InputReader.BUTTON_SHIFT_UP == 0, "the box's button 5 does not shift up")

	pedals.axes[2] = 1.0
	out = r.read(0.016)
	_check(is_equal_approx(out.throttle, 1.0), "the bound pedal moves the throttle: %.2f" % out.throttle)

	# D-173: a pedal set reporting 0 on every axis (asleep, unplugged
	# pedals) reads as released, not as the half travel 0 calibrates to.
	pedals.axes = {2: 0.0}
	out = r.read(0.016)
	_check(is_zero_approx(out.throttle) and r.silent, "a silent pedal set reads as released: %.2f" % out.throttle)

	# Plugged in the other way round: the binding follows the GUID. Its
	# other pedals rest at one end of their travel, so it is not silent.
	pedals.axes = {2: 0.0, 3: -1.0}
	fake.table = {0: pedals, 1: box}
	out = r.read(0.016)
	_check(is_equal_approx(out.throttle, 0.5), "after re-plugging, still the pedal: %.2f" % out.throttle)

	# The pedal set unplugged: nothing reads the throttle, not the box.
	fake.table = {1: box}
	out = r.read(0.016)
	_check(is_zero_approx(out.throttle), "pedals gone: throttle %.2f" % out.throttle)

	# A real gamepad still works as the fallback, and only it.
	var pad := {"guid": "0300cccc00000000gamepad00000000", "gamepad": true,
		"axes": {JOY_AXIS_TRIGGER_RIGHT: 0.0}, "buttons": []}
	fake.table = {0: box, 1: pedals, 2: pad}
	r.bind(r.axes["throttle"], -1)
	out = r.read(0.016)
	_check(is_zero_approx(out.throttle) and out.buttons & InputReader.BUTTON_SHIFT_UP == 0,
		"gamepad at rest, box held: throttle %.2f" % out.throttle)
	pad.axes[JOY_AXIS_TRIGGER_RIGHT] = 1.0
	out = r.read(0.016)
	_check(is_equal_approx(out.throttle, 1.0), "the gamepad's trigger moves the throttle: %.2f" % out.throttle)
	_check(r.pad_guid == pad.guid, "the gamepad is remembered by GUID")

	r.free()
	print("input binding: %s" % ("PASS" if failures.is_empty() else "FAIL (%d)" % failures.size()))
	quit(0 if failures.is_empty() else 1)
