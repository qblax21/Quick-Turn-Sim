# SPDX-License-Identifier: Apache-2.0
# Drift judging on screen (D-114), on tracks with judged zones only:
#   readout  live slip angle, the zone being judged, the last corner's score
#            (line, angle, style out of 40, 40, 20; D-119) and the lap so far
#   panel    after each lap, and on F9: every corner's score and why, the
#            lap's score and the best, the corner that cost the most, and
#            the rear tyres' heat, wear and grip at the end of it (D-145)
#   tandem   chasing the computer's lead car (D-137): the live gap, each
#            corner's tandem score (close, angle, line out of 50, 30, 20) and
#            after the lap its total and the corner that cost the most
# Display only; the judging is in the core (qts-sim/src/drift.rs, tandem.rs).
extends VBoxContainer

const SHOW_AFTER_LAP_S := 12.0

var readout: Label
var panel: PanelContainer
var rows: VBoxContainer
var serial := -1
var hide_at := 0.0
var pinned := false
# The tandem battle's standing (D-142), shown at the top of the panel.
var battle_text := ""


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", 8)
	readout = Label.new()
	readout.add_theme_font_size_override("font_size", 18)
	add_child(readout)
	panel = PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0, 0, 0, 0.7)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	rows = VBoxContainer.new()
	panel.add_child(rows)
	panel.visible = false
	add_child(panel)
	visible = false


# Shows the battle's standing after a judged run, with the run's zones.
func show_battle(text: String, d: Dictionary) -> void:
	battle_text = text
	_build(d)
	panel.visible = true
	hide_at = Time.get_ticks_msec() / 1000.0 + SHOW_AFTER_LAP_S


func toggle_panel() -> void:
	pinned = not panel.visible
	panel.visible = pinned


func _row(text: String, size: int, colour := Color(1, 1, 1)) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", colour)
	rows.add_child(l)


static func _tandem_parts(z: Dictionary) -> String:
	return "close %2.0f  angle %2.0f  line %2.0f%s" % [z.proximity * 50.0, z.angle * 30.0, z.line * 20.0,
		("  contact x%d" % z.contacts) if z.contacts > 0 else ""]


static func _parts(z: Dictionary) -> String:
	return "line %2.0f  angle %2.0f  style %2.0f" % [z.line * 40.0, z.angle * 40.0, z.style * 20.0]


# The zone just driven, in numbers (D-162): entry speed, mean and largest
# angle, line, how cleanly the slide was there from the start, and any
# penalty.
static func _breakdown(z: Dictionary) -> String:
	var tail: String = ("  PENALTY " + str(z.get("penalty_text", ""))) if z.get("penalty", false) else ""
	return "  in %3.0f km/h  angle %2.0f mean %2.0f max  line %3.0f%%  transition %3.0f%%%s" % [
		z.get("entry_kmh", 0.0), z.get("mean_angle", 0.0), z.get("max_angle", 0.0),
		z.get("line", 0.0) * 100.0, z.get("transition", 0.0) * 100.0, tail]


func update_from(d: Dictionary) -> void:
	visible = d.get("active", false)
	if not visible:
		return
	var lines: Array = []
	var zone: String = d.get("zone", "")
	lines.append("DRIFT  %3.0f deg%s" % [d.get("angle", 0.0), ("   judging " + zone) if zone != "" else ""])
	if d.get("has_last_zone", false):
		var z: Dictionary = d.last_zone
		lines.append("%s  %3.0f   %s" % [z.name, z.total, "penalty" if z.penalty else _parts(z)])
		lines.append(_breakdown(z))
	if d.get("zones_so_far", 0) > 0:
		lines.append("lap so far %4.1f  (%d corners)" % [d.lap_so_far, d.zones_so_far])
	# Tandem (D-137): chasing the computer's lead car.
	if d.get("has_tandem", false):
		var t: Dictionary = d.tandem
		lines.append("TANDEM  gap %4.1f m" % t.gap)
		if t.has_last_zone:
			var z: Dictionary = t.last_zone
			lines.append("%s  %3.0f   %s" % [z.name, z.total, "lost the lead" if z.lost else _tandem_parts(z)])
	readout.text = "\n".join(lines)
	var s: int = d.get("serial", 0)
	if s != serial and d.get("has_lap", false):
		serial = s
		_build(d)
		if not panel.visible:
			panel.visible = true
			hide_at = Time.get_ticks_msec() / 1000.0 + SHOW_AFTER_LAP_S
	if panel.visible and not pinned and hide_at > 0.0 and Time.get_ticks_msec() / 1000.0 > hide_at:
		panel.visible = false
		hide_at = 0.0


func _build(d: Dictionary) -> void:
	for c in rows.get_children():
		c.queue_free()
	if battle_text != "":
		for line in battle_text.split("\n"):
			_row(line, 20, Color(0.6, 1.0, 0.7))
	var best: float = d.get("best", -1.0)
	_row("Drift lap  %.1f / 100%s%s" % [d.lap_total, "" if d.lap_counted else "   (lap not counted)",
		("   best %.1f" % best) if best >= 0.0 else ""], 20, Color(1.0, 0.85, 0.4))
	# Rear tyre condition at the end of the lap (D-145): orange when the
	# heat has taken grip away.
	var tyres: String = d.get("rear_tyres", "")
	if tyres != "":
		_row(tyres, 16, Color(1.0, 0.6, 0.3) if d.get("rear_grip", 1.0) < 0.93 else Color(0.85, 0.85, 0.85))
	# Coach (D-118): the corner that cost the most points, and why.
	var coach: String = d.get("coach", "")
	if coach != "":
		_row(coach, 17, Color(0.55, 0.85, 1.0))
	if d.get("has_tandem", false) and not d.tandem.zones.is_empty():
		var t: Dictionary = d.tandem
		_row("Tandem  %.1f / 100" % t.lap_total, 18, Color(1.0, 0.85, 0.4))
		if t.coach != "":
			_row(t.coach, 16, Color(0.55, 0.85, 1.0))
		for z in t.zones:
			if z.get("missed", false):
				_row("--   not judged", 15, Color(0.6, 0.6, 0.6))
			else:
				_row("%-3s %5.1f   %s" % [z.name, z.total, "lost the lead" if z.lost else _tandem_parts(z)], 15)
	for z in d.get("zones", []):
		if z.get("missed", false):
			_row("--   not judged", 15, Color(0.6, 0.6, 0.6))
			continue
		var colour := Color(1.0, 0.5, 0.45) if z.penalty else (Color(0.5, 0.95, 0.55) if z.total >= 70.0 else Color(1, 1, 1))
		_row("%-3s %5.1f   %s   %s" % [z.name, z.total, "" if z.penalty else _parts(z), z.text], 15, colour)
