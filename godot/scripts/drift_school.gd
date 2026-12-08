# SPDX-License-Identifier: Apache-2.0
# Drift school (D-169): the drill buttons and the live hint, text only. The
# core judges each drill from the car's slip angle, yaw rate, throttle,
# steering and clutch; this panel only shows what it says.
extends CanvasLayer

var sim
var brief: Label
var hint: Label
var status: Label
var bar: ProgressBar
var wait := 0.0


func setup(bridge) -> void:
	sim = bridge


func _ready() -> void:
	var panel := PanelContainer.new()
	panel.position = Vector2(maxf(get_viewport().get_visible_rect().size.x - 520.0, 24.0), 24)
	panel.custom_minimum_size = Vector2(480, 0)
	add_child(panel)
	var margin := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 12)
	panel.add_child(margin)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	margin.add_child(box)
	var title := Label.new()
	title.text = "Drift school"
	title.add_theme_font_size_override("font_size", 20)
	box.add_child(title)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	for d in [["Steady donut", "donut"], ["Figure-8", "figure8"], ["Clutch kick", "clutch_kick"]]:
		var b := Button.new()
		b.text = d[0]
		b.focus_mode = Control.FOCUS_NONE
		var name: String = d[1]
		b.pressed.connect(func() -> void: sim.drill_start(name))
		row.add_child(b)
	brief = Label.new()
	brief.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	brief.add_theme_font_size_override("font_size", 14)
	brief.text = "Pick a drill. Drive to the skidpad circle; the hints follow your slip angle, yaw and throttle."
	box.add_child(brief)
	hint = Label.new()
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint.add_theme_font_size_override("font_size", 22)
	box.add_child(hint)
	bar = ProgressBar.new()
	bar.max_value = 1.0
	bar.show_percentage = false
	bar.custom_minimum_size = Vector2(0, 12)
	box.add_child(bar)
	status = Label.new()
	status.add_theme_font_size_override("font_size", 14)
	box.add_child(status)


func _process(delta: float) -> void:
	wait -= delta
	if wait > 0.0:
		return
	wait = 0.1
	var d: Dictionary = sim.drill_state()
	if not d.get("active", false):
		return
	brief.text = d.brief
	hint.text = d.hint
	status.text = d.status + ("   PASSED" if d.passed else "")
	# D-189: how much of the drill the force feedback spent clipping.
	status.text += "   FFB clipped %.1f %% of the drill" % d.get("ffb_clip_percent", 0.0)
	bar.value = d.progress
