# SPDX-License-Identifier: Apache-2.0
# D-198: the performance overlay's numbers and the report Shift+F6 saves.
# Feeds the overlay synthetic frame times (more than its ring holds, so the
# 1 % low's histogram has to follow the ring round), one 80 ms spike, then
# saves a report and reads it back.
#   godot --headless --path godot --script res://tests/perf_report.gd
extends SceneTree

const PerfOverlay := preload("res://scripts/perf_overlay.gd")

var failures := PackedStringArray()


func _check(ok: bool, what: String) -> void:
	if not ok:
		failures.append(what)


func _initialize() -> void:
	var overlay: Control = PerfOverlay.new()
	overlay.visible = false
	root.add_child(overlay)
	await process_frame
	# 40 000 frames at 10 ms (past the 32 768-frame ring), then 60 s at
	# 16 ms with one in fifty at 20 ms and one spike of 80 ms.
	for i in 40000:
		overlay._process(0.010)
	for i in 3750:
		var ms := 20.0 if i % 50 == 0 else 16.0
		if i == 2000:
			ms = 80.0
		overlay._process(ms / 1000.0)
	# The last 10 s are about 620 frames, 2 % of them at 20 ms: the 1 % low
	# is 20.
	var low: float = overlay.low_ms()
	_check(absf(low - 20.0) < 0.15, "1%% low %.2f ms, expected 20" % low)
	var recent: PackedFloat32Array = overlay.recent()
	# 60 s of 16 ms frames with the slow ones and the spike: about 3 730.
	_check(recent.size() >= 3700 and recent.size() <= 3750, "60 s of frames: %d" % recent.size())

	var path: String = overlay.save_report({"display/vsync": "off", "graphics/preset": "High"}, {"car": "test", "demo": false})
	_check(path != "", "report not written")
	var text := FileAccess.get_file_as_string(path) if path != "" else ""
	for section in ["[summary]", "[spikes]", "[hardware]", "[physics]", "[session]", "[settings]", "[frames_ms]"]:
		_check(text.contains(section), "report lacks " + section)
	_check(text.contains("spikes = 1\n"), "report should list one spike")
	_check(text.contains(": 80.0 ms"), "the 80 ms spike is not listed")
	_check(text.contains("graphics/preset = High"), "settings not in the report")
	_check(text.contains("cpu = "), "hardware not in the report")
	var frames := text.get_slice("[frames_ms]", 1).strip_edges().split("\n")
	_check(frames.size() - 1 == recent.size(), "frames listed %d, held %d" % [frames.size() - 1, recent.size()])
	if path != "":
		DirAccess.remove_absolute(path)
	overlay.queue_free()

	if failures.is_empty():
		print("perf report: PASS (1%% low %.2f ms, %d frames in the report)" % [low, recent.size()])
	else:
		for f in failures:
			print("perf report: FAIL ", f)
	quit(0 if failures.is_empty() else 1)
