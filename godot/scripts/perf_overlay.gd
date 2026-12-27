# SPDX-License-Identifier: Apache-2.0
# Performance overlay (F6) and report (Shift+F6) (D-198). Display only: the
# frame times are this renderer's own; every physics figure comes from the
# host thread, which steps the physics and force feedback at a fixed rate
# apart from rendering.
#
#   frame    frame time now, the worst over the last second and the 1 % low
#            (the 99th-percentile frame time over the last 10 s, as fps),
#            and a graph of the last 120 frames (red above 33 ms)
#   render   the main viewport's CPU and GPU render time (Godot's own
#            timers, measured only while the overlay is up)
#   physics  the fixed rate and the rate measured over the last second, and
#            the mean and worst time of one tick (physics and force
#            feedback) against the tick budget
#   memory   the process's RAM (working set) and dedicated video memory,
#            as Windows counts them, read twice a second
#   overlay  what this overlay itself costs per frame, measured
#
# Frame times are kept whether or not the overlay is shown (one float per
# frame), so Shift+F6 can always save the last 60 s to the save folder's
# perf/ with the spikes, the settings and the hardware.
extends Control

const HISTORY := 120
const WINDOW_S := 1.0
# Frame times kept for the report: 60 s at up to 540 fps.
const RING := 32768
const REPORT_S := 60.0
# The 1 % low: a histogram of the last LOW_S of frame times in BIN_MS bins
# up to BINS * BIN_MS, kept as frames come and go, so no sort per frame.
const LOW_S := 10.0
const BIN_MS := 0.1
const BINS := 1000
# Text is laid out again only this often; the graph redraws every frame.
const TEXT_EVERY_S := 0.25
const MEMORY_EVERY_S := 0.5
# A spike in the report: a frame over twice the median and over 20 ms.
const SPIKE_MIN_MS := 20.0

var sim
var ring := PackedFloat32Array()
var head := 0          # next slot
var count := 0         # frames held, up to RING
var hist := PackedInt32Array()
var low_tail := 0      # oldest frame in the histogram, a ring index
var low_n := 0
var low_sum := 0.0
var window_worst := 0.0
var window_elapsed := 0.0
var shown_worst := 0.0
var text_wait := 0.0
var memory_wait := 0.0
var memory := {}
var status_seen := {}
var measuring := false
var cost_us := 0.0     # smoothed cost of this overlay per frame, µs
var label: Label


# The buffers exist from creation: frames are recorded before the overlay
# is first shown, and even before it enters the tree.
func _init() -> void:
	ring.resize(RING)
	hist.resize(BINS + 1)


func _ready() -> void:
	custom_minimum_size = Vector2(520, 170)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	label = Label.new()
	label.add_theme_font_size_override("font_size", 14)
	label.position = Vector2(8, 4)
	add_child(label)
	visibility_changed.connect(_on_visibility)


func setup(bridge) -> void:
	sim = bridge


func _on_visibility() -> void:
	# Godot's render timers cost a little; run them only while shown.
	var on := is_visible_in_tree()
	if on != measuring:
		measuring = on
		RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), on)


func _bin(ms: float) -> int:
	return clampi(int(ms / BIN_MS), 0, BINS)


# Wall-clock time of the last frame (D-206): Godot's `delta` is clamped, so
# a long hitch was recorded as no more than 150 ms. The longer of the two
# is kept (the headless check feeds its own deltas).
var last_frame_usec := 0


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	var ms := delta * 1000.0
	if last_frame_usec > 0:
		ms = maxf(ms, (t0 - last_frame_usec) / 1000.0)
	last_frame_usec = t0
	# The ring is about to overwrite the histogram's oldest frame.
	if low_n >= RING - 1:
		var oldest := ring[low_tail]
		hist[_bin(oldest)] -= 1
		low_sum -= oldest
		low_n -= 1
		low_tail = (low_tail + 1) % RING
	ring[head] = ms
	head = (head + 1) % RING
	count = mini(count + 1, RING)
	# The 1 % low's window: add the new frame, drop the old.
	hist[_bin(ms)] += 1
	low_n += 1
	low_sum += ms
	while low_sum > LOW_S * 1000.0 and low_n > 1:
		var old := ring[low_tail]
		hist[_bin(old)] -= 1
		low_sum -= old
		low_n -= 1
		low_tail = (low_tail + 1) % RING
	if not visible:
		return
	window_worst = maxf(window_worst, ms)
	window_elapsed += delta
	if window_elapsed >= WINDOW_S:
		shown_worst = window_worst
		window_worst = 0.0
		window_elapsed = 0.0
	memory_wait -= delta
	if memory_wait <= 0.0 and sim != null:
		memory_wait = MEMORY_EVERY_S
		memory = sim.process_memory()
	text_wait -= delta
	if text_wait <= 0.0:
		text_wait = TEXT_EVERY_S
		_layout_text(ms)
	queue_redraw()
	_cost(Time.get_ticks_usec() - t0)


func _cost(us: int) -> void:
	cost_us += 0.02 * (float(us) - cost_us)


# The 99th-percentile frame time over the window, ms.
func low_ms(share: float = 0.01) -> float:
	if low_n == 0:
		return 0.0
	var want := int(ceil(share * low_n))
	var seen := 0
	for b in range(BINS, -1, -1):
		seen += hist[b]
		if seen >= want:
			return (b + 0.5) * BIN_MS
	return 0.0


func update_from(status: Dictionary) -> void:
	# Kept for the next text layout and the report; nothing else per call.
	status_seen = status


func _layout_text(now_ms: float) -> void:
	var status := status_seen
	var fixed: int = status.get("tick_rate_fixed", 0)
	var budget_us := 1.0e6 / maxf(float(fixed), 1.0)
	var worst_us: float = status.get("step_worst_us", 0.0)
	var low := low_ms()
	var vp := get_viewport().get_viewport_rid()
	var lines: Array = []
	lines.append("frame %5.1f ms (%3.0f fps)   worst %5.1f ms last second   1%% low %3.0f fps (%.1f ms)" % [
		now_ms, 1000.0 / maxf(now_ms, 0.001), shown_worst, 1000.0 / maxf(low, 0.001), low])
	lines.append("render  CPU %5.2f ms   GPU %5.2f ms" % [
		RenderingServer.viewport_get_measured_render_time_cpu(vp),
		RenderingServer.viewport_get_measured_render_time_gpu(vp)])
	lines.append("physics + FFB  fixed %d Hz, measured %4.0f Hz   step mean %4.0f µs, worst %4.0f µs of %4.0f µs (%3.0f%%)" % [
		fixed, status.get("tick_rate", 0.0), status.get("step_mean_us", 0.0), worst_us,
		budget_us, 100.0 * worst_us / budget_us])
	var mb := 1.0 / (1024.0 * 1024.0)
	lines.append("memory  RAM %4.0f MB   VRAM %4.0f MB dedicated%s" % [
		float(memory.get("working_set", 0)) * mb, float(memory.get("video_local", 0)) * mb,
		"" if memory.get("video_local", 0) > 0 else " (not reported here)"])
	lines.append("overlay %.3f ms a frame   Shift+F6 saves a 60 s report" % (cost_us / 1000.0))
	label.text = "\n".join(lines)


func _draw() -> void:
	var t0 := Time.get_ticks_usec()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.55))
	# Frame-time graph along the bottom, 0 to 50 ms, with a 33 ms line.
	var h := 34.0
	var top := size.y - h - 4.0
	var w := size.x - 16.0
	var bar := w / float(HISTORY)
	var n := mini(count, HISTORY)
	for i in n:
		var ms: float = ring[(head - n + i + RING) % RING]
		var bh: float = clampf(ms / 50.0, 0.0, 1.0) * h
		var colour := Color(0.85, 0.25, 0.2) if ms > 33.4 else Color(0.4, 0.85, 0.45)
		draw_rect(Rect2(8.0 + i * bar, top + h - bh, maxf(bar - 1.0, 1.0), bh), colour)
	var y33 := top + h - (33.3 / 50.0) * h
	draw_dashed_line(Vector2(8, y33), Vector2(8 + w, y33), Color(1, 1, 1, 0.5), 1.0, 4.0)
	_cost(Time.get_ticks_usec() - t0)


# The last `seconds` of frame times, oldest first.
func recent(seconds: float = REPORT_S) -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var sum := 0.0
	var n := 0
	while n < count and sum < seconds * 1000.0:
		sum += ring[(head - 1 - n + RING) % RING]
		n += 1
	out.resize(n)
	for i in n:
		out[i] = ring[(head - n + i + RING) % RING]
	return out


# Writes the report to the save folder's perf/; returns its path, or "".
func save_report(settings_values: Dictionary, extra: Dictionary = {}) -> String:
	var frames := recent()
	if frames.is_empty():
		return ""
	var sorted := frames.duplicate()
	sorted.sort()
	var n := sorted.size()
	var total := 0.0
	for f in frames:
		total += f
	var pct := func(p: float) -> float: return sorted[clampi(int(ceil(p * n)) - 1, 0, n - 1)]
	var median: float = pct.call(0.5)
	var lines := PackedStringArray()
	var stamp := Time.get_datetime_string_from_system(false, true)
	lines.append("# Quick Turn Sim performance report (D-198)")
	lines.append("# saved %s, version %s" % [stamp, sim.version() if sim != null else "?"])
	lines.append("")
	lines.append("[summary]")
	lines.append("seconds = %.2f" % (total / 1000.0))
	lines.append("frames = %d" % n)
	lines.append("mean_fps = %.1f" % (1000.0 * n / maxf(total, 0.001)))
	lines.append("median_ms = %.2f" % median)
	lines.append("p99_ms = %.2f" % pct.call(0.99))
	lines.append("low_1pct_fps = %.1f" % (1000.0 / maxf(pct.call(0.99), 0.001)))
	lines.append("low_0_1pct_fps = %.1f" % (1000.0 / maxf(pct.call(0.999), 0.001)))
	lines.append("worst_ms = %.2f" % sorted[n - 1])
	lines.append("overlay_cost_ms = %.3f" % (cost_us / 1000.0))
	# Spikes: when, how long.
	var spikes := PackedStringArray()
	var at := 0.0
	for f in frames:
		if f > maxf(2.0 * median, SPIKE_MIN_MS):
			spikes.append("%.3f s: %.1f ms" % [at / 1000.0, f])
		at += f
	lines.append("spikes = %d" % spikes.size())
	lines.append("")
	lines.append("[spikes]  # frames over twice the median and over %.0f ms, by time from the start" % SPIKE_MIN_MS)
	lines.append_array(spikes)
	lines.append("")
	lines.append("[hardware]")
	lines.append("os = %s %s" % [OS.get_name(), OS.get_version()])
	lines.append("cpu = %s (%d threads)" % [OS.get_processor_name(), OS.get_processor_count()])
	lines.append("gpu = %s (%s)" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_video_adapter_vendor()])
	lines.append("gpu_api = %s" % RenderingServer.get_video_adapter_api_version())
	lines.append("renderer = %s" % ProjectSettings.get_setting("rendering/renderer/rendering_method", ""))
	var mem := OS.get_memory_info()
	lines.append("ram_total_mb = %.0f" % (float(mem.get("physical", 0)) / 1048576.0))
	var screen := DisplayServer.window_get_current_screen()
	lines.append("screen = %s at %.0f Hz" % [DisplayServer.screen_get_size(screen), DisplayServer.screen_get_refresh_rate(screen)])
	if get_viewport() != null:
		lines.append("window = %s" % get_viewport().get_visible_rect().size)
	if sim != null:
		var pm: Dictionary = sim.process_memory()
		lines.append("process_ram_mb = %.0f" % (float(pm.get("working_set", 0)) / 1048576.0))
		lines.append("process_vram_mb = %.0f" % (float(pm.get("video_local", 0)) / 1048576.0))
	lines.append("")
	lines.append("[physics]")
	for key in ["tick_rate_fixed", "tick_rate", "step_mean_us", "step_worst_us", "worst_wake_ticks", "dropped_time"]:
		lines.append("%s = %s" % [key, status_seen.get(key, "")])
	lines.append("")
	lines.append("[session]")
	for key in extra:
		lines.append("%s = %s" % [key, extra[key]])
	lines.append("")
	lines.append("[settings]")
	var keys := settings_values.keys()
	keys.sort()
	for key in keys:
		lines.append("%s = %s" % [key, settings_values[key]])
	lines.append("")
	lines.append("[frames_ms]  # every frame of the last %.0f s, oldest first" % REPORT_S)
	for f in frames:
		lines.append("%.3f" % f)
	DirAccess.make_dir_recursive_absolute("user://perf")
	var path := "user://perf/perf_%s.txt" % stamp.replace(":", "").replace("-", "").replace(" ", "_")
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_string("\n".join(lines) + "\n")
	file.close()
	return ProjectSettings.globalize_path(path)
