# SPDX-License-Identifier: Apache-2.0
# Frame intervals around loading (D-195): the time between drawn frames,
# kept from `start()` until `stop()`, and a summary of how many frames a
# headset would have missed. In VR the main thread has to hand the runtime
# a frame every 11.1 ms (90 Hz); a longer gap there is a dropped frame (the
# runtime repeats or reprojects the last one), whatever the headset.
# Loaded with preload (no class_name: the global class cache is the
# editor's, and the game runs from the source tree without it).
extends RefCounted

var _ticks: PackedInt64Array = PackedInt64Array()
var _marks: Array = []
var _running := false


func start() -> void:
	_ticks.clear()
	_marks.clear()
	_running = true
	_ticks.append(Time.get_ticks_usec())
	if not RenderingServer.frame_post_draw.is_connected(_on_drawn):
		RenderingServer.frame_post_draw.connect(_on_drawn)


func stop() -> void:
	_running = false
	if RenderingServer.frame_post_draw.is_connected(_on_drawn):
		RenderingServer.frame_post_draw.disconnect(_on_drawn)


# A named moment (for the report: which gap a phase fell in).
func mark(label: String) -> void:
	if _running:
		_marks.append([label, Time.get_ticks_usec()])


func _on_drawn() -> void:
	if _running:
		_ticks.append(Time.get_ticks_usec())


# Gaps in ms between drawn frames that ended in [from_us, to_us); to_us 0
# means to the end.
func gaps_ms(from_us: int = 0, to_us: int = 0) -> PackedFloat64Array:
	var out := PackedFloat64Array()
	for i in range(1, _ticks.size()):
		if _ticks[i] >= from_us and (to_us == 0 or _ticks[i] < to_us):
			out.append((_ticks[i] - _ticks[i - 1]) / 1000.0)
	return out


# One line: frames, the longest gap, gaps over 1.5 frame times at 90 and
# 72 Hz, and the frames a 90 Hz headset would have missed in all.
func summary_between(from_us: int, to_us: int) -> String:
	var g := gaps_ms(from_us, to_us)
	if g.is_empty():
		return "no frames"
	var longest := 0.0
	var over90 := 0
	var over72 := 0
	var missed90 := 0
	var budget := 1000.0 / 90.0
	for x in g:
		longest = maxf(longest, x)
		if x > budget * 1.5:
			over90 += 1
			missed90 += int(floor(x / budget)) - 1
		if x > 1000.0 / 72.0 * 1.5:
			over72 += 1
	var sorted := Array(g)
	sorted.sort()
	return "%d frames, longest gap %.1f ms, median %.1f ms; gaps over 1.5 frames at 90 Hz: %d (%d frames missed), at 72 Hz: %d" % [
		g.size(), longest, sorted[sorted.size() / 2], over90, missed90, over72]


# Gaps over `ms`, each with the marks inside it, for finding the cause.
func long_gaps(ms: float) -> Array:
	var out := []
	for i in range(1, _ticks.size()):
		var gap := (_ticks[i] - _ticks[i - 1]) / 1000.0
		if gap <= ms:
			continue
		var inside := []
		for m in _marks:
			if m[1] >= _ticks[i - 1] and m[1] <= _ticks[i]:
				inside.append("%s +%.0f" % [m[0], (m[1] - _ticks[i - 1]) / 1000.0])
		out.append("%.1f ms (%s)" % [gap, ", ".join(inside)])
	return out
