# SPDX-License-Identifier: Apache-2.0
# Garage: adjust the car's setup for one track, save it under a name and
# pick it for the next drive. The ranges, the defaults and the check that a
# setup is valid all come from the core; this screen only edits numbers.
extends CanvasLayer

signal closed(setup_name)

var sim
var settings
var car_id := ""
var track_id := ""
var items: Array = []
var values := {}          # key -> value, only keys moved off the car's value
var sliders := {}         # key -> HSlider
var readouts := {}        # key -> Label
var name_edit: LineEdit
var saved_list: OptionButton
var saved_names: PackedStringArray
var status: Label
var summary: Label
var sheet_dialog: FileDialog
# The drift setup sheet (D-197): narrower, sourced ranges and presets, for
# cars that have one. `drift` shows it in place of the full garage.
var drift_sheet := {}
var drift := false


func setup(bridge, store, car: String, track: String) -> void:
	sim = bridge
	settings = store
	car_id = car
	track_id = track


func _ready() -> void:
	layer = 20
	drift_sheet = sim.drift_sheet(car_id)
	_build()


# Rebuilds the screen in the other mode, keeping the values being edited.
func _toggle_drift() -> void:
	var kept := values.duplicate()
	drift = not drift
	for child in get_children():
		child.queue_free()
	sliders = {}
	readouts = {}
	summary = null
	_build()
	_apply_values(kept)
	status.text = "Drift sheet: every range is what real drift builds of this car's reference model run; the source is under each slider. Presets start from the safe drift baseline." if drift else "Full garage."


func _build() -> void:
	items = drift_sheet["items"] if drift and drift_sheet.has("items") else sim.setup_items(car_id)
	var shade := ColorRect.new()
	shade.color = Color(0.03, 0.05, 0.08, 1.0)
	shade.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(shade)
	var margin := MarginContainer.new()
	margin.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	for side in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 28)
	add_child(margin)
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 10)
	margin.add_child(outer)

	var title := Label.new()
	title.text = "Garage: %s at %s" % [sim.describe("cars", car_id).get("name", car_id), sim.describe("tracks", track_id).get("name", track_id)]
	title.add_theme_font_size_override("font_size", 28)
	outer.add_child(title)
	var note := Label.new()
	note.text = "Ranges are what a club car of this class can be set to. Every value starts from the car's data file, which is itself a placeholder (see STATUS.md). The setup is saved with each replay and best lap."
	note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	note.add_theme_font_size_override("font_size", 13)
	outer.add_child(note)
	# Damage from the session being driven (D-185), if any.
	if sim.is_running():
		var bent := alignment_lines(sim.hud())
		if not bent.is_empty():
			var damage := Label.new()
			damage.text = "Bent in this session (repaired on restart, on top of the values below):\n" + "\n".join(bent)
			damage.add_theme_color_override("font_color", Color(1.0, 0.6, 0.45))
			damage.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			outer.add_child(damage)
	# Cold pressures are set here; the hot ones come from the last drive.
	var pressures = settings.get_value("garage/pressures/" + car_id)
	var pressure_note := Label.new()
	pressure_note.add_theme_font_size_override("font_size", 13)
	pressure_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if pressures is Dictionary and pressures.has("hot"):
		var parts: Array = []
		var names := ["FL", "FR", "RL", "RR"]
		for i in 4:
			parts.append("%s %.0f -> %.0f kPa" % [names[i], (pressures.cold[i] - 101325.0) / 1000.0, (pressures.hot[i] - 101325.0) / 1000.0])
		pressure_note.text = "Tire pressure, cold as set -> hottest on the last drive (%s): %s. Pressure rises with the air in the tire as it warms; set cold pressures with that in mind." % [pressures.track, ", ".join(parts)]
	else:
		pressure_note.text = "Tire pressures are set cold. Drive this car once and the hot pressures it reached are shown here."
	outer.add_child(pressure_note)

	# Saved setups and the name to save under.
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 10)
	outer.add_child(top)
	var load_label := Label.new()
	load_label.text = "Saved:"
	top.add_child(load_label)
	saved_list = OptionButton.new()
	saved_list.custom_minimum_size = Vector2(240, 0)
	saved_list.item_selected.connect(_on_pick)
	top.add_child(saved_list)
	var name_label := Label.new()
	name_label.text = "Name:"
	top.add_child(name_label)
	name_edit = LineEdit.new()
	name_edit.custom_minimum_size = Vector2(220, 0)
	name_edit.placeholder_text = "e.g. Ridgeline dry"
	name_edit.max_length = 60
	top.add_child(name_edit)
	for entry in [["Save", _on_save], ["Delete", _on_delete], ["All to car values", _on_reset],
			["Export sheet", _on_export], ["Load sheet...", _on_load_sheet]]:
		var b := Button.new()
		b.text = entry[0]
		b.pressed.connect(entry[1])
		top.add_child(b)
	# One click back to a forgiving drift setup (D-127), for cars that have one.
	if not sim.safe_drift_baseline(car_id).is_empty():
		var safe := Button.new()
		safe.text = "Safe drift baseline"
		safe.tooltip_text = "A forgiving drift setup to return to; the drift coach compares a spin's setup against it."
		safe.pressed.connect(_on_safe_baseline)
		top.add_child(safe)
	if drift_sheet.has("items"):
		var sheet_button := Button.new()
		sheet_button.text = "Full garage" if drift else "Drift sheet"
		sheet_button.tooltip_text = "The drift setup sheet: camber, caster, toe, Ackermann, differential, pressures, springs and dampers in the ranges real drift builds of this car run, with presets."
		sheet_button.pressed.connect(_toggle_drift)
		top.add_child(sheet_button)
	if drift:
		# Presets (D-197), each over the safe drift baseline, with which way
		# it moves the drift angle (checked by tests/drift_sheet.rs).
		var row := HFlowContainer.new()
		row.add_theme_constant_override("h_separation", 8)
		outer.add_child(row)
		var label := Label.new()
		label.text = "Drift presets:"
		row.add_child(label)
		for preset in drift_sheet.get("presets", []):
			var b := Button.new()
			b.text = preset.name
			b.tooltip_text = "%s: %s. %s" % [preset.group, preset.expect, preset.note]
			b.pressed.connect(func() -> void:
				_apply_values(preset["values"])
				status.text = "%s (%s): %s." % [preset.name, preset.expect, preset.note])
			row.add_child(b)

	# D-175: the car's base setups, and a setup as a short code to share,
	# on a row of their own.
	var share := HBoxContainer.new()
	share.add_theme_constant_override("separation", 8)
	outer.add_child(share)
	var base_label := Label.new()
	base_label.text = "Base setups:"
	share.add_child(base_label)
	for base in sim.setup_bases(car_id):
		var b := Button.new()
		b.text = base.name
		b.tooltip_text = "A base setup shipped with the car; adjust from here."
		b.pressed.connect(func() -> void:
			_apply_values(base["values"])
			status.text = "Loaded %s." % base.name)
		share.add_child(b)
	var copy := Button.new()
	copy.text = "Copy setup"
	copy.tooltip_text = "Puts this setup on the clipboard as a short code."
	copy.pressed.connect(func() -> void:
		var code: String = sim.setup_share_code(car_id, values)
		DisplayServer.clipboard_set(code)
		status.text = "Copied: %s" % code)
	share.add_child(copy)
	var paste := Button.new()
	paste.text = "Paste setup"
	paste.tooltip_text = "Reads a setup code from the clipboard."
	paste.pressed.connect(func() -> void:
		var got: Dictionary = sim.setup_from_code(car_id, DisplayServer.clipboard_get().strip_edges())
		if got.has("error"):
			status.text = "Not pasted: %s." % got.error
		else:
			_apply_values(got["values"])
			status.text = "Pasted a setup.")
	share.add_child(paste)

	# The adjustments, grouped, in two columns.
	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	outer.add_child(scroll)
	var columns := HBoxContainer.new()
	columns.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_theme_constant_override("separation", 40)
	scroll.add_child(columns)
	var left := VBoxContainer.new()
	left.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(left)
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	columns.add_child(right)
	var group := ""
	var column := left
	for item in items:
		if item.group != group:
			group = item.group
			# Gearing and the differential go in the right column.
			if group in ["Brakes", "Differential", "Gearing", "Anti-roll bars"]:
				column = right
			var heading := Label.new()
			heading.text = group
			heading.add_theme_font_size_override("font_size", 20)
			column.add_child(heading)
		_item_row(column, item)
	# What the numbers do, in physical terms, from the core.
	var heading := Label.new()
	heading.text = "What it does"
	heading.add_theme_font_size_override("font_size", 20)
	left.add_child(heading)
	summary = Label.new()
	summary.add_theme_font_size_override("font_size", 14)
	summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	left.add_child(summary)

	var bottom := HBoxContainer.new()
	bottom.add_theme_constant_override("separation", 12)
	outer.add_child(bottom)
	var done := Button.new()
	done.text = "Use this setup and return"
	done.custom_minimum_size = Vector2(260, 44)
	done.pressed.connect(_on_done)
	bottom.add_child(done)
	status = Label.new()
	status.add_theme_color_override("font_color", Color(1.0, 0.85, 0.4))
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bottom.add_child(status)

	sheet_dialog = FileDialog.new()
	sheet_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	sheet_dialog.access = FileDialog.ACCESS_FILESYSTEM
	sheet_dialog.use_native_dialog = true
	sheet_dialog.filters = PackedStringArray(["*.txt, *.setup ; Setup sheets"])
	sheet_dialog.file_selected.connect(_on_sheet_chosen)
	add_child(sheet_dialog)

	_refresh_saved(settings.get_setup(car_id, track_id))
	_on_pick(saved_list.selected)
	done.grab_focus.call_deferred()


func _item_row(parent: Control, item: Dictionary) -> void:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = item.label
	label.custom_minimum_size = Vector2(250, 0)
	row.add_child(label)
	var slider := HSlider.new()
	slider.min_value = item.min
	slider.max_value = item.max
	slider.step = item.step
	slider.value = item.default
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size = Vector2(180, 0)
	row.add_child(slider)
	var readout := Label.new()
	readout.custom_minimum_size = Vector2(190, 0)
	row.add_child(readout)
	var key: String = item.key
	slider.value_changed.connect(func(v: float) -> void:
		if absf(v - item.default) < 0.5 * item.step:
			values.erase(key)
		else:
			values[key] = v
		_show(key))
	parent.add_child(row)
	# What raising it does, in a line (D-175).
	if item.get("effect", "") != "":
		var effect := Label.new()
		effect.text = "    " + item.effect
		effect.add_theme_font_size_override("font_size", 12)
		effect.add_theme_color_override("font_color", Color(0.72, 0.74, 0.78))
		parent.add_child(effect)
	sliders[key] = slider
	readouts[key] = readout
	_show(key)


func _item(key: String) -> Dictionary:
	for item in items:
		if item.key == key:
			return item
	return {}


func _format(item: Dictionary, v: float) -> String:
	var decimals := 0 if item.step >= 1.0 else (1 if item.step >= 0.1 else 2)
	var text := ("%." + str(decimals) + "f %s") % [v, item.unit]
	if item.unit == "kPa":
		text += " (%.1f psi)" % (v * 0.145038)
	if item.unit == "mode":
		text = ["open", "clutch pack", "locked"][clampi(roundi(v), 0, 2)]
	return text


func _show(key: String) -> void:
	var item := _item(key)
	var v: float = sliders[key].value if sliders.has(key) else item.default
	var text := _format(item, v)
	if values.has(key):
		text += "   car: " + _format(item, item.default).split(" (")[0]
	readouts[key].text = text
	readouts[key].add_theme_color_override("font_color", Color(1.0, 0.8, 0.35) if values.has(key) else Color(0.85, 0.88, 0.9))
	_update_summary()


func _update_summary() -> void:
	if summary == null:
		return
	var lines: PackedStringArray = sim.setup_summary(car_id, values)
	summary.text = "\n".join(lines) if lines.size() > 0 else sim.last_error()


func _refresh_saved(select_name: String) -> void:
	saved_names = sim.setup_list(car_id, track_id)
	saved_list.clear()
	saved_list.add_item("Car as delivered")
	for n in saved_names:
		saved_list.add_item(n)
	var index := saved_names.find(select_name)
	saved_list.select(index + 1 if index >= 0 else 0)


func _apply_values(new_values: Dictionary) -> void:
	values = {}
	for item in items:
		var v: float = new_values.get(item.key, item.default)
		sliders[item.key].set_value_no_signal(v)
		if new_values.has(item.key):
			values[item.key] = v
		_show(item.key)
	# Keys this view does not show (the drift sheet is a part of the
	# garage) are kept, not dropped.
	for key in new_values:
		if not values.has(key) and _item(key).is_empty():
			values[key] = new_values[key]


func _on_pick(index: int) -> void:
	if index <= 0:
		name_edit.text = ""
		_apply_values({})
		return
	var loaded: Dictionary = sim.setup_load(car_id, track_id, saved_names[index - 1])
	if loaded.is_empty():
		status.text = sim.last_error()
		return
	name_edit.text = loaded.name
	_apply_values(loaded.values)
	status.text = ""


func _on_save() -> void:
	var setup_name := name_edit.text.strip_edges()
	if setup_name == "":
		status.text = "Give the setup a name first."
		return
	if sim.setup_save(car_id, track_id, setup_name, values):
		_refresh_saved(setup_name)
		status.text = "Saved \"%s\"." % setup_name
	else:
		status.text = sim.last_error()


func _on_delete() -> void:
	var index := saved_list.selected
	if index <= 0:
		return
	sim.setup_delete(car_id, track_id, saved_names[index - 1])
	_refresh_saved("")
	_on_pick(0)
	status.text = "Deleted."


func _on_export() -> void:
	var path: String = sim.setup_sheet_export(car_id, track_id, name_edit.text.strip_edges(), values)
	status.text = ("Setup sheet written to " + path) if path != "" else sim.last_error()


func _on_load_sheet() -> void:
	sheet_dialog.popup_centered_ratio(0.6)


func _on_sheet_chosen(path: String) -> void:
	var loaded: Dictionary = sim.setup_from_sheet(car_id, path)
	if loaded.is_empty():
		status.text = sim.last_error()
		return
	name_edit.text = loaded.name
	_apply_values(loaded.values)
	status.text = "Loaded \"%s\" from the sheet; Save keeps it under that name." % loaded.name


func _on_safe_baseline() -> void:
	var base: Dictionary = sim.safe_drift_baseline(car_id)
	_apply_values(base.get("values", {}))
	status.text = "Safe drift baseline set; Save keeps it under a name."


func _on_reset() -> void:
	_apply_values({})
	status.text = "Every value is back to the car's own."


func _same(a: Dictionary, b: Dictionary) -> bool:
	if a.size() != b.size():
		return false
	for key in a:
		if not b.has(key) or absf(float(a[key]) - float(b[key])) > 1e-6:
			return false
	return true


# Uses what is on screen. A setup with changes but no saved name is used
# for the next drive as "unnamed" and not kept.
func _on_done() -> void:
	var setup_name := name_edit.text.strip_edges()
	# Named only if it is exactly what is saved under that name.
	var saved: bool = setup_name in saved_names and _same(sim.setup_load(car_id, track_id, setup_name).get("values", {}), values)
	if not sim.setup_use(car_id, setup_name if saved else "", values):
		status.text = sim.last_error()
		return
	settings.set_setup(car_id, track_id, setup_name if saved else "")
	settings.save()
	closed.emit(setup_name if saved else ("" if values.is_empty() else "unnamed"))


# The corners knocked out by hits (D-185), one line each, from the core's
# hud values; empty when nothing is bent.
static func alignment_lines(values: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	var toe: PackedFloat64Array = values.get("alignment_toe_deg", PackedFloat64Array())
	var camber: PackedFloat64Array = values.get("alignment_camber_deg", PackedFloat64Array())
	var names := ["Front left", "Front right", "Rear left", "Rear right"]
	for i in mini(toe.size(), 4):
		if absf(toe[i]) > 0.005 or absf(camber[i]) > 0.005:
			out.append("%s: toe %+.2f° (%s), camber %+.2f°" % [names[i], toe[i], "in" if toe[i] > 0.0 else "out", camber[i]])
	return out
