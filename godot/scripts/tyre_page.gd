# SPDX-License-Identifier: Apache-2.0
# The tyre page (D-165), F11 while driving: read only. The car's front and
# rear tyre curves as the core works them out now (at each axle's load,
# tread temperature and pressure), friction against slip angle (left) and
# slip ratio (right), with each wheel's operating point as a dot: where on
# its curve the tyre is working. Front blue, rear orange. The values are
# the tyre files' and PLACEHOLDER until validated against measured data.
# Drawn, no assets; refreshed 15 times a second.
extends CanvasLayer

const SIZE := Vector2(760, 330)
const COLOURS := [Color(0.35, 0.65, 1.0), Color(1.0, 0.6, 0.2)]
const REFRESH_S := 1.0 / 15.0

var sim
var page := {}
var wait := 0.0
var canvas: Control
var label: Label


func setup(bridge) -> void:
	sim = bridge


func _ready() -> void:
	var panel := PanelContainer.new()
	# On the right, clear of the timing and the track map.
	panel.position = Vector2(maxf(get_viewport().get_visible_rect().size.x - SIZE.x - 48.0, 24.0), 110)
	add_child(panel)
	var box := VBoxContainer.new()
	panel.add_child(box)
	label = Label.new()
	label.add_theme_font_size_override("font_size", 14)
	box.add_child(label)
	canvas = Control.new()
	canvas.custom_minimum_size = SIZE
	canvas.draw.connect(_draw_plots)
	box.add_child(canvas)


func _process(delta: float) -> void:
	wait -= delta
	if wait > 0.0:
		return
	wait = REFRESH_S
	page = sim.tyre_page()
	if page.is_empty():
		label.text = "Tyres: no session"
		return
	var lines := ["Tyres (F11 closes). PLACEHOLDER values until validated against measured data."]
	for a in 2:
		var ax: Dictionary = page.axles[a]
		lines.append("%s  %s: load %4.0f N, tread %3.0f C, %3.0f kPa" % [["Front", "Rear"][a], ax.name, ax.load, ax.temp, ax.pressure_kpa])
	label.text = "\n".join(lines)
	canvas.queue_redraw()


func _draw_plots() -> void:
	if page.is_empty():
		return
	var w := (SIZE.x - 30.0) / 2.0
	var font := ThemeDB.fallback_font
	var mu_max := 0.1
	for ax in page.axles:
		for key in ["lat", "long"]:
			for v in ax[key]:
				mu_max = maxf(mu_max, absf(v.y))
	mu_max *= 1.15
	var points: PackedFloat32Array = page.points
	for plot in 2:
		var origin := Vector2(10.0 + plot * (w + 10.0), SIZE.y - 20.0)
		var h := SIZE.y - 30.0
		var x_max: float = 15.0 if plot == 0 else 0.3
		canvas.draw_rect(Rect2(origin.x, origin.y - h, w, h), Color(0, 0, 0, 0.55))
		canvas.draw_string(font, origin + Vector2(4, 14), "slip angle, deg (0 to 15)" if plot == 0 else "slip ratio (0 to 0.3)", HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
		canvas.draw_string(font, Vector2(origin.x + 4, origin.y - h + 14), "friction, max %.2f" % mu_max, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
		var to_px := func(x: float, y: float) -> Vector2:
			return Vector2(origin.x + w * clampf(x / x_max, 0.0, 1.0), origin.y - h * clampf(y / mu_max, 0.0, 1.0))
		for a in 2:
			var curve: PackedVector2Array = page.axles[a]["lat" if plot == 0 else "long"]
			var pts := PackedVector2Array()
			for v in curve:
				pts.append(to_px.call(v.x, v.y))
			canvas.draw_polyline(pts, COLOURS[a], 2.0)
		# The wheels: front left, front right, rear left, rear right.
		for wheel in 4:
			var i := wheel * 4
			var x: float = points[i] if plot == 0 else absf(points[i + 2])
			var y: float = points[i + 1] if plot == 0 else absf(points[i + 3])
			canvas.draw_circle(to_px.call(x, y), 5.0, COLOURS[wheel / 2])
			canvas.draw_arc(to_px.call(x, y), 5.0, 0.0, TAU, 12, Color(1, 1, 1), 1.0)
