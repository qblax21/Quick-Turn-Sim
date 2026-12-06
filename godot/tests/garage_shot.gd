# SPDX-License-Identifier: Apache-2.0
# Development tool: opens the garage for a car and track and saves a
# screenshot, to check its layout by eye (D-175). Needs a display.
#   godot --path godot --script res://tests/garage_shot.gd -- CAR TRACK OUTPUT.png
extends SceneTree

const Garage := preload("res://scripts/garage.gd")


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 3:
		printerr("usage: -- CAR TRACK OUTPUT.png")
		quit(2)
		return
	var main = load("res://main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	await process_frame
	var garage = Garage.new()
	garage.setup(main.sim, main.settings, args[0], args[1])
	root.add_child(garage)
	for i in range(10):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_viewport().get_texture().get_image().save_png(args[2])
	print("saved ", args[2])
	quit(0)
