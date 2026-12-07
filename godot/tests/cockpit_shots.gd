# SPDX-License-Identifier: Apache-2.0
# Development tool: cockpit screenshots at fixed points round a track, for
# comparing how it looks from the seat before and after a change (D-181).
# Starts the real main scene, then stops the simulation's clock and puts
# the car, and the seat camera with it, at each point on the track's first
# path, facing along it, with the HUD hidden. Needs a display.
#   godot --path godot --script res://tests/cockpit_shots.gd -- CAR TRACK OUT_PREFIX [DIST ...] [-- extra]
# Saves OUT_PREFIX_<dist>.png for each distance in metres along the path.
extends SceneTree


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		printerr("usage: -- CAR TRACK OUT_PREFIX [DIST ...]")
		quit(2)
		return
	var distances: Array = []
	for k in range(3, args.size()):
		if args[k].is_valid_float():
			distances.append(float(args[k]))
	if distances.is_empty():
		distances = [120.0, 300.0, 525.0, 760.0, 1100.0, 1550.0]
	var main = load("res://main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	var presets: PackedStringArray = main.sim.list_ids("ffb")
	# Device "": no wheel is opened (the attached one is never driven).
	main._start_driving(args[0], args[1], true, true, presets[0], "", false)
	if not main.sim.is_running():
		printerr("session did not start: " + main.sim.last_error())
		quit(1)
		return
	main.cockpit_view = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	# Let the scene build and its pipelines compile.
	for i in range(90):
		await process_frame
	var spawn: Transform3D = main.sim.car_transform()
	var spawn_ground: Vector3 = main.sim.ground_heights(PackedVector3Array([spawn.origin]))[0]
	var ride := spawn.origin.y - spawn_ground.y
	var states: PackedFloat32Array = main.sim.wheel_states()
	main.set_process(false)
	main.hud.visible = false
	var path: Dictionary = main.sim.track_paths()[0]
	var points: PackedVector3Array = path.points
	var along: PackedFloat32Array = path.distances
	var failed := false
	for d in distances:
		var i := 0
		while i < along.size() - 2 and along[i + 1] < d:
			i += 1
		var p: Vector3 = points[i].lerp(points[i + 1], clampf((d - along[i]) / maxf(along[i + 1] - along[i], 0.001), 0.0, 1.0))
		var ahead: Vector3 = points[mini(i + 3, points.size() - 1)] - points[maxi(i - 1, 0)]
		ahead.y = 0.0
		ahead = ahead.normalized()
		var ground: Vector3 = main.sim.ground_heights(PackedVector3Array([p]))[0]
		var xform := Transform3D(Basis.looking_at(ahead, Vector3.UP), Vector3(p.x, ground.y + ride, p.z))
		main.car_view.update(xform, states, 0.0)
		main._update_camera(xform, 0.0)
		for f in range(4):
			await process_frame
		await RenderingServer.frame_post_draw
		var file := "%s_%04d.png" % [args[2], int(d)]
		var error := root.get_viewport().get_texture().get_image().save_png(file)
		print("saved %s (%d)" % [file, error])
		failed = failed or error != OK
	main.sim.stop_session()
	quit(1 if failed else 0)
