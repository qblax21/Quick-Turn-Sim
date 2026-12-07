# SPDX-License-Identifier: Apache-2.0
# Hot-plug of the devices the controls are bound to (D-182), as read through
# Godot's joypads. Each frame `update` is given the input reader; a bound
# device that is missing, or one with a bound pedal that has gone silent
# (every axis exactly 0, D-173) after reporting data earlier in the session,
# makes the state "lost". When every bound device is back and reporting,
# the state is "back" until the player resumes. The reader reads a missing
# device's pedals as 0 and its buttons as up meanwhile (input_reader.gd),
# so nothing it held is applied; the caller pauses the session.
#
# Devices are matched by GUID and slot (D-171), so the same device comes
# back under its bindings whatever number Godot now gives it.
extends RefCounted

# "ok", "lost" or "back".
var state := "ok"
# Why it was lost: "disconnected" or "no data".
var reason := ""
# Names of the devices concerned, for the banner.
var names: Array = []
# Devices (by key) that have reported data since the session began: only
# those can go silent; one that never did is handled at the start (D-173).
var had_data := {}
# The same for the core's own device reads (D-131), by its input_silent.
var core_had_data := false


func reset() -> void:
	state = "ok"
	reason = ""
	names = []
	had_data = {}
	core_had_data = false


# `core_silent`: the core reports a device it reads on the physics thread
# silent (its status' input_silent).
func update(reader, core_silent: bool) -> String:
	var report: Dictionary = reader.device_report()
	var missing: Array = []
	var silent: Array = []
	for d in report.devices:
		if not d.present:
			missing.append(d.name)
		elif d.silent:
			if had_data.has(d.key):
				silent.append(d.name)
		elif d.pedal:
			had_data[d.key] = true
	if core_silent:
		if core_had_data:
			silent.append("the wheel")
	else:
		core_had_data = true
	if not missing.is_empty():
		state = "lost"
		reason = "disconnected"
		names = missing
	elif not silent.is_empty():
		state = "lost"
		reason = "no data"
		names = silent
	elif state == "lost":
		state = "back"
	return state


# The player asks to drive on. Granted unless a device is still lost.
func resume() -> bool:
	if state == "lost":
		return false
	state = "ok"
	reason = ""
	names = []
	return true
