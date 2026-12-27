# SPDX-License-Identifier: Apache-2.0
# Front-end entry point. Owns the bridge to the simulation core and switches
# between the menu and driving. Nothing here computes physics, timing or
# force feedback: it sends inputs and draws what the core reports.
extends Node3D

const Menu := preload("res://scripts/menu.gd")
const InputSetup := preload("res://scripts/input_setup.gd")
const InputReader := preload("res://scripts/input_reader.gd")
const DeviceWatch := preload("res://scripts/device_watch.gd")
const World := preload("res://scripts/world.gd")
const PhotoMode := preload("res://scripts/photo_mode.gd")
const Wizard := preload("res://scripts/wizard.gd")
const CarView := preload("res://scripts/car_view.gd")
const Hud := preload("res://scripts/hud.gd")
const SkidMarks := preload("res://scripts/skid_marks.gd")
const TyreSmoke := preload("res://scripts/tyre_smoke.gd")
const Audio := preload("res://scripts/audio.gd")
const Settings := preload("res://scripts/settings.gd")
const SettingsScreen := preload("res://scripts/settings_screen.gd")
const LiveInputs := preload("res://scripts/live_inputs.gd")
const Vr := preload("res://scripts/vr.gd")
const Garage := preload("res://scripts/garage.gd")
const FfbPage := preload("res://scripts/ffb_page.gd")
var silent_check := 0.0
# The VR view (D-176), when started with --vr and OpenXR is running.
var vr = null
const ReplayPicker := preload("res://scripts/replay_picker.gd")
const ReplayView := preload("res://scripts/replay_view.gd")
const SteamKit := preload("res://scripts/steam_kit.gd")
const Title := preload("res://scripts/title.gd")
const ChampionshipScreen := preload("res://scripts/championship.gd")
const PauseMenu := preload("res://scripts/pause_menu.gd")
const Results := preload("res://scripts/results.gd")
const SoundPanel := preload("res://scripts/sound_panel.gd")
const TyrePage := preload("res://scripts/tyre_page.gd")
const Records := preload("res://scripts/records.gd")
const DriftSchool := preload("res://scripts/drift_school.gd")
const FfbAb := preload("res://scripts/ffb_ab.gd")
const InputDelayTest := preload("res://scripts/input_delay_test.gd")
# Automatically saved session replays kept; older ones are deleted.
const KEEP_SESSION_REPLAYS := 20
# Sessions shorter than this are not kept, s.
const MIN_SESSION_REPLAY_S := 10.0

# In the seat view the ghost is hidden when it is this close, so it never
# fills the windscreen.
const GHOST_HIDE_DISTANCE := 5.0

var sim  # SimBridge, from the binding library
var settings
var reader
var menu
var setup
var settings_screen
var title
# Scenery behind the title screen: a track with a camera flying round it.
var scenery
var scenery_points := PackedVector3Array()
var scenery_s := 0.0
var scenery_aim := Vector3.ZERO
var pause_menu
var results
# The last drive request, so a session can be restarted or driven again.
var last_drive: Array = []
var photo_mode
# Highest hot tire pressure per wheel this session, Pa absolute, for the garage.
var hot_pressure_peak: Array = [0.0, 0.0, 0.0, 0.0]
var cold_pressure_set: Array = [0.0, 0.0, 0.0, 0.0]
# Counted laps or runs this session: {time, cones}.
var session_laps: Array = []
var session_runs_seen := 0
var session_started_ms := 0
var session_replay := ""
var replay_picker
var replay_view
var session_car := ""
# The championship event being driven (D-139), -1 for none.
var champ_index := -1
var champ_kind := ""
var champ_pace := 0.85
# Human mistakes of the race's computer car, 0 to 1 (D-168).
var champ_mistakes := 0.0
var champ_note := ""
var champ_screen
# The tandem battle (D-142): on, this session's run recorded, when the next
# run (or the championship) follows, and the standing.
var battle_mode := false
var battle_run_done := false
var battle_next_ms := 0
var battle_text := ""
var battle_check := false
var session_track := ""
var world
var car_view
var ghost_view
var opponent_view
var skid_marks
var tyre_smoke
var hud
var audio
var camera: Camera3D
var sun: DirectionalLight3D
var environment: Environment
# C switches between the driver's seat and the chase camera.
var cockpit_view := true
var show_ghost := true
# Track map: 0 off, 1 whole track, 2 zoomed north up, 3 zoomed heading up.
var map_mode := 1
var paused := false
# A lost wheel (D-140): the banner, and a wheel read through Godot's own
# joypad input (not the physics-thread path) that went away: its name and
# the index it had.
var wheel_banner: CanvasLayer
var wheel_label: Label
# Bound devices coming and going, through Godot's joypads (D-182).
var device_watch = DeviceWatch.new()
var telemetry_on := false
var replay_on := false
# Set by the self-test in place of the player's controls.
var fixed_input := {}
# The self-test drives with fixed input: the real wheel and pedals stay off.
var self_testing := false


# Content packs (D-152): each car's model ships as its own pack in packs/
# beside the executable, so a change to one car, or to the game's code,
# leaves the others byte for byte as they were and a Steam update stays
# small. Loaded before anything below asks for a model. In the editor the
# files are in the project and there is no packs folder.
func _enter_tree() -> void:
	var dir := OS.get_executable_path().get_base_dir().path_join("packs")
	if not DirAccess.dir_exists_absolute(dir):
		return
	var names := DirAccess.get_files_at(dir)
	names.sort()
	for file in names:
		if file.ends_with(".pck") and not ProjectSettings.load_resource_pack(dir.path_join(file)):
			push_error("Could not load the content pack %s." % file)


func _ready() -> void:
	# --vr (D-176): OpenXR must be on from the engine's start.
	if Vr.relaunch_if_needed():
		get_tree().quit(0)
		return
	if Vr.wanted():
		vr = Vr.new()
		add_child(vr)
		if not vr.start():
			vr.queue_free()
			vr = null
			# No headset (D-183): the game runs on the screen, menus and all.
			# Godot's own blocking alert is off (project.godot), so say it here.
			_vr_fallback_notice()
	if not ClassDB.class_exists("SimBridge"):
		_fatal("The simulation library is not loaded.\nBuild it first (see README), then restart.")
		return
	sim = ClassDB.instantiate("SimBridge")
	# The wheel list is read on a worker thread (D-206): start now, so it
	# is ready before the drive menu asks.
	if sim.has_method("ffb_devices_refresh"):
		sim.ffb_devices_refresh()
	get_window().title = sim.product_name()
	var data_dir := _find_data_dir()
	if data_dir == "" or not sim.set_data_dir(data_dir):
		_fatal("The data folder was not found next to the application or the project.")
		return
	sim.set_ghost_dir(ProjectSettings.globalize_path("user://ghosts"))
	sim.set_setup_dir(ProjectSettings.globalize_path("user://setups"))
	sim.championship_open(ProjectSettings.globalize_path("user://championship.txt"))

	settings = Settings.new()
	add_child(settings)
	if _switch_renderer():
		return
	reader = InputReader.new()
	reader.sim_bridge = sim
	add_child(reader)
	reader.pause_pressed.connect(_on_pause_button)
	reader.point_pressed.connect(func(action: String) -> void:
		if sim and sim.is_running() and not loading and not photo_mode:
			_practice_point(action == "restore_point"))
	audio = Audio.new()
	add_child(audio)

	# Lighting: a mid-afternoon sun with long-range shadows, under a generated
	# sky with a sun disc and a thin layer of cloud. All made here; no images.
	sun = DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-36.0, 35.0, 0.0)
	sun.light_color = Color(1.0, 0.95, 0.86)
	sun.light_energy = 1.35
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 260.0
	sun.directional_shadow_blend_splits = true
	sun.shadow_blur = 1.2
	sun.light_angular_distance = 0.6
	add_child(sun)
	var horizon := Color(0.74, 0.81, 0.89)
	var clouds := NoiseTexture2D.new()
	clouds.width = 1024
	clouds.height = 512
	clouds.seamless = true
	var cloud_noise := FastNoiseLite.new()
	cloud_noise.seed = 4
	cloud_noise.frequency = 0.008
	cloud_noise.fractal_octaves = 5
	clouds.noise = cloud_noise
	var cloud_ramp := Gradient.new()
	cloud_ramp.set_offset(0, 0.52)
	cloud_ramp.set_color(0, Color(0, 0, 0))
	cloud_ramp.set_offset(1, 0.78)
	cloud_ramp.set_color(1, Color(1, 1, 1))
	clouds.color_ramp = cloud_ramp
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.20, 0.40, 0.76)
	sky_material.sky_horizon_color = horizon
	sky_material.sky_curve = 0.12
	sky_material.sky_cover = clouds
	sky_material.sky_cover_modulate = Color(1.0, 1.0, 1.0, 0.55)
	sky_material.ground_horizon_color = horizon
	sky_material.ground_bottom_color = Color(0.30, 0.36, 0.28)
	sky_material.sun_angle_max = 8.0
	sky_material.sun_curve = 0.08
	var sky := Sky.new()
	sky.sky_material = sky_material
	environment = Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_energy = 0.75
	environment.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	environment.tonemap_exposure = 1.0
	environment.glow_enabled = true
	environment.glow_intensity = 0.25
	environment.glow_hdr_threshold = 1.2
	environment.fog_enabled = true
	environment.fog_light_color = horizon
	environment.fog_density = 0.0006
	environment.fog_sun_scatter = 0.15
	environment.fog_aerial_perspective = 0.2
	var world_env := WorldEnvironment.new()
	world_env.environment = environment
	add_child(world_env)

	camera = Camera3D.new()
	camera.far = 3000.0
	camera.near = 0.1
	camera.position = Vector3(0.0, 6.0, 12.0)
	add_child(camera)

	settings.changed.connect(_apply_settings)
	_apply_settings()
	_show_menu()
	# First run: no controls set up yet (D-085).
	var startup_bench := false
	for arg in OS.get_cmdline_user_args():
		startup_bench = startup_bench or arg.begins_with("--startup-bench=")
	if not startup_bench and not settings.get_value("input/wizard_done") and not FileAccess.file_exists(InputReader.CONFIG_PATH):
		_show_wizard()
	if "--self-test" in OS.get_cmdline_args() or "--self-test" in OS.get_cmdline_user_args():
		_self_test.call_deferred()
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--render-bench="):
			_render_bench.call_deferred(arg.get_slice("=", 1))
		elif arg == "--wheel-pick-check":
			_wheel_pick_check.call_deferred()
		elif arg == "--input-delay-check":
			_input_delay_check.call_deferred()
		elif arg == "--practice-check":
			_practice_check.call_deferred()
		elif arg == "--ffb-ab-check":
			_ffb_ab_check.call_deferred()
		elif arg.begins_with("--steam-kit="):
			_steam_kit.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--track-look="):
			_track_look.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--battle-check"):
			_battle_check.call_deferred()
		elif arg.begins_with("--wheel-loss-check"):
			_wheel_loss_check.call_deferred()
		elif arg.begins_with("--championship-check"):
			_championship_check.call_deferred()
		elif arg.begins_with("--startup-bench="):
			_startup_bench.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--memory-check"):
			_memory_check.call_deferred()
		elif arg.begins_with("--title-shot="):
			_title_shot.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--drift-school-shot="):
			_drift_school_shot.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--tyre-page-shot="):
			_tyre_page_shot.call_deferred(arg.get_slice("=", 1))
		elif arg.begins_with("--ffb-meter-shot="):
			_ffb_meter_shot.call_deferred(arg.get_slice("=", 1))


# The computer drives Ridgeline with the force-feedback meter open; a
# picture after 40 s, then quit (D-123: checks the meter's layout).
func _ffb_meter_shot(path: String) -> void:
	self_testing = true
	await _start_driving("hatch_tern_gt", "ridgeline_circuit", false, false, "fanatec_csl_elite", "", false)
	sim.set_ai_driver("grip", 0.8)
	hud.toggle_ffb_meter()
	await get_tree().create_timer(40.0).timeout
	get_viewport().get_texture().get_image().save_png(path)
	print("ffb meter shot saved: ", path, " suggested gain ", sim.status().get("suggested_gain", -1.0))
	sim.stop_session()
	get_tree().quit()


# Drift school's panel with the donut drill started (D-169); a picture
# after 3 s, then quit. No wheel is opened; nobody drives.
func _drift_school_shot(path: String) -> void:
	self_testing = true
	_start_drift_school("coupe_kestrel_rc", "fanatec_csl_elite", "", false)
	sim.drill_start("donut")
	await get_tree().create_timer(3.0).timeout
	get_viewport().get_texture().get_image().save_png(path)
	print("drift school shot saved: ", path)
	sim.stop_session()
	get_tree().quit()


# The computer drives Ridgeline with the tyre page open (D-165); a picture
# after 25 s, then quit. No wheel is opened.
func _tyre_page_shot(path: String) -> void:
	self_testing = true
	await _start_driving("hatch_tern_gt", "ridgeline_circuit", false, false, "fanatec_csl_elite", "", false)
	sim.set_ai_driver("grip", 0.9)
	_toggle_tyre_page()
	await get_tree().create_timer(25.0).timeout
	get_viewport().get_texture().get_image().save_png(path)
	print("tyre page shot saved: ", path)
	sim.stop_session()
	get_tree().quit()


# Saves a picture of the title screen and quits, for checking its layout
# without a person at the screen.
func _title_shot(path: String) -> void:
	for i in 30:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(path)
	print("title shot saved: ", path)
	get_tree().quit()


# The data folder sits beside the executable in a packaged build and beside
# the Godot project in the repository.
func _find_data_dir() -> String:
	var candidates := [
		OS.get_executable_path().get_base_dir().path_join("data"),
		ProjectSettings.globalize_path("res://").path_join("../data").simplify_path(),
	]
	for dir in candidates:
		if DirAccess.dir_exists_absolute(dir.path_join("cars")):
			return dir
	return ""


# The renderer is chosen when Godot starts, so a change of "display/renderer"
# (D-136) restarts the game once with --rendering-method. Started with any
# arguments of the game's own (the bench, the self-test, the kit), it keeps
# whatever renderer it was given. If the restarted game still runs the
# other renderer, Godot fell back on its own (no usable Vulkan), and the
# setting follows, so the two never chase each other.
func _switch_renderer() -> bool:
	var wanted: String = settings.RENDERING_METHODS[clampi(int(settings.get_value("display/renderer")), 0, 1)]
	var running := RenderingServer.get_current_rendering_method()
	var user_args := OS.get_cmdline_user_args()
	if running == wanted:
		return false
	if "--qts-restarted" in user_args:
		if running == "gl_compatibility":
			settings.values["display/renderer"] = 1
			settings.save()
			push_warning("Vulkan is not available; using the OpenGL renderer.")
		return false
	if not user_args.is_empty():
		return false
	var relaunch := Array(OS.get_cmdline_args())
	# Godot keeps its own options out of that list; run from the project
	# folder rather than an exported build, the project path is one.
	if not OS.has_feature("template"):
		relaunch.append_array(["--path", ProjectSettings.globalize_path("res://")])
	relaunch.append_array(["--rendering-method", wanted, "--rendering-driver", "opengl3" if wanted == "gl_compatibility" else "vulkan"])
	relaunch.append_array(["--", "--qts-restarted"])
	OS.create_process(OS.get_executable_path(), PackedStringArray(relaunch))
	get_tree().quit(0)
	return true


func _apply_settings() -> void:
	var window := get_window()
	var fullscreen: bool = settings.get_value("display/fullscreen")
	var wanted := Window.MODE_FULLSCREEN if fullscreen else Window.MODE_WINDOWED
	if (window.mode == Window.MODE_FULLSCREEN) != fullscreen:
		window.mode = wanted
	DisplayServer.window_set_vsync_mode(
		DisplayServer.VSYNC_ENABLED if settings.get_value("display/vsync") else DisplayServer.VSYNC_DISABLED)
	var msaa: int = clampi(settings.get_value("display/msaa"), 0, settings.MSAA_MODES.size() - 1)
	get_viewport().msaa_3d = settings.MSAA_MODES[msaa]
	var screen_aa: int = clampi(settings.get_value("display/screen_aa"), 0, settings.SCREEN_AA_MODES.size() - 1)
	get_viewport().screen_space_aa = settings.SCREEN_AA_MODES[screen_aa]
	sun.shadow_enabled = settings.get_value("display/shadows")
	environment.ssao_enabled = settings.get_value("display/ambient_occlusion")
	# Light: Godot's lowest SSAO quality, one blur pass; full: the project's
	# own (medium quality, two passes). Both at half resolution.
	if settings.get_value("display/ao_light"):
		RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_VERY_LOW, true, 0.5, 1, 50.0, 300.0)
	else:
		RenderingServer.environment_set_ssao_quality(RenderingServer.ENV_SSAO_QUALITY_MEDIUM, true, 0.5, 2, 50.0, 300.0)
	camera.fov = clampf(settings.get_value("display/fov"), 30.0, 110.0)
	get_viewport().scaling_3d_scale = clampf(settings.get_value("display/render_scale"), 0.5, 1.0)
	Engine.max_fps = settings.frame_cap_fps()
	if tyre_smoke:
		tyre_smoke.set_quality(settings.get_value("display/smoke"))
	AudioServer.set_bus_volume_db(0, linear_to_db(maxf(settings.get_value("audio/volume"), 0.0001)))


# Started with --self-test: drive the first car on the first track at half
# throttle for three seconds, print what happened and quit with 0 if the
# car moved. Used to check a packaged build on a clean machine.
func _self_test() -> void:
	var cars: PackedStringArray = sim.list_ids("cars")
	var tracks: PackedStringArray = sim.list_ids("tracks")
	var presets: PackedStringArray = sim.list_ids("ffb")
	if cars.is_empty() or tracks.is_empty() or presets.is_empty():
		printerr("self-test: no data found")
		get_tree().quit(1)
		return
	print("self-test: %s, data %s" % [sim.product_name(), _find_data_dir()])
	# The car's model comes from its own pack in a packaged build (D-152).
	var model := "res://assets/cars/%s.glb" % cars[0]
	if not ResourceLoader.exists(model):
		printerr("self-test: no model for %s: its pack did not load" % cars[0])
		get_tree().quit(1)
		return
	print("self-test: model %s loaded" % model)
	self_testing = true
	await _start_driving(cars[0], tracks[0], true, true, presets[0], "", false)
	if not sim.is_running():
		printerr("self-test: session did not start: " + sim.last_error())
		get_tree().quit(1)
		return
	var began := Time.get_ticks_msec()
	fixed_input = {"steer": 0.0, "throttle": 0.5, "brake": 0.0, "clutch": 0.0, "handbrake": 0.0, "buttons": 0}
	# --self-test-seconds=N drives longer (the demo's memory check, D-115).
	var seconds := 3.0
	for arg in OS.get_cmdline_user_args() + OS.get_cmdline_args():
		if arg.begins_with("--self-test-seconds="):
			seconds = maxf(arg.get_slice("=", 1).to_float(), 3.0)
	while Time.get_ticks_msec() - began < seconds * 1000.0:
		await get_tree().process_frame
	var speed: float = sim.hud().get("speed", 0.0)
	var status: Dictionary = sim.status()
	print("self-test: %s on %s, %.1f m/s after %.0f s, physics %.0f Hz" % [cars[0], tracks[0], speed, seconds, status.get("tick_rate", 0.0)])
	sim.stop_session()
	get_tree().quit(0 if speed > 2.0 else 1)


# The render bench (D-117, D-122, D-125). Started with
#   -- --render-bench=Low|High|all [--bench-low-end] [--bench-seconds=N]
#      [--bench-3d-height=N] [--bench-cap=N] [--bench-soak] [--bench-vsync] [--bench-track=ID]
#      [--bench-car=ID]
#      [--bench-overlay]
# The computer drives the Kestrel RC round Harrow from a standing start,
# sliding through the judged zones, seen from the chase camera with vsync
# and the frame cap off. Frame times are recorded from 5 s in until the lap
# ends (or BENCH_MAX_S, or --bench-seconds). Every run of the command writes
# one results file to send back: beside the game executable in an exported
# build, in user://bench otherwise. --bench-low-end caps the 3D resolution at
# 1280x720 (D-125); started with --gpu-index 1 as well it uses a second GPU
# if there is one, and the file says which adapter actually ran.
const BENCH_MAX_S := 300
const LOW_END_HEIGHT := 720.0
const HITCH_MS := 50.0


func _render_bench(which: String) -> void:
	var low_end := "--bench-low-end" in OS.get_cmdline_user_args()
	var limit := float(BENCH_MAX_S)
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-seconds="):
			limit = clampf(arg.get_slice("=", 1).to_float(), 10.0, BENCH_MAX_S * (12 if "--bench-soak" in OS.get_cmdline_user_args() else 1))
	# "VeryLow" for "Very Low" (D-136), to be run with --rendering-method
	# gl_compatibility: a preset cannot change the renderer of a running game.
	if which.to_lower() == "verylow":
		which = "Very Low"
	var presets: Array = ["Low", "High"] if which.to_lower() == "all" else [which]
	var kept: Dictionary = settings.values.duplicate()
	var results: Array = []
	for preset in presets:
		var r: Dictionary = await _bench_one(preset, low_end, limit)
		if r.is_empty():
			settings.values = kept
			settings.save()
			get_tree().quit(1)
			return
		results.append(r)
		settings.values = kept.duplicate()
	settings.values = kept
	settings.save()
	var path := _write_bench_results(results, low_end)
	print("render bench: results written to ", path)
	get_tree().quit(0)


# --bench-track=ID drives that track instead of Harrow (D-187), for the
# minimum-spec runs on the drift course.
func _bench_track() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-track="):
			return arg.get_slice("=", 1)
	return "harrow_drift_park"


# --bench-car=ID drives that car instead of the Kestrel RC (D-200), to check
# each car's pack loads its shaders from the game's cache.
func _bench_car() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-car="):
			return arg.get_slice("=", 1)
	return "coupe_kestrel_rc"


func _bench_one(preset: String, low_end: bool, limit: float) -> Dictionary:
	settings.apply_graphics_preset(preset)
	# --bench-vsync keeps vsync on, as players have it by default (D-138).
	var vsync := "--bench-vsync" in OS.get_cmdline_user_args()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if vsync else DisplayServer.VSYNC_DISABLED)
	# --bench-cap=N caps the frame rate at N (D-134); uncapped otherwise.
	Engine.max_fps = 0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-cap="):
			Engine.max_fps = maxi(arg.get_slice("=", 1).to_int(), 0)
	self_testing = true
	# The computer drives a real drift lap of Harrow (D-122), with no assists,
	# as a player would have to.
	settings.values["menu/traction_control"] = false
	await _start_driving(_bench_car(), _bench_track(), false, false, sim.list_ids("ffb")[0], "", false)
	if not sim.is_running():
		printerr("render bench: session did not start: " + sim.last_error())
		return {}
	# Real pixels (D-141): the visible rect is in the stretched canvas's units.
	var size := Vector2(DisplayServer.window_get_size())
	if low_end and size.y > LOW_END_HEIGHT:
		# The 3D drawn at 1280x720 (or less), whatever the window.
		get_viewport().scaling_3d_scale = minf(settings.get_value("display/render_scale"), LOW_END_HEIGHT / size.y)
	# --bench-3d-height=N draws the 3D at exactly N lines, above the window's
	# own if need be: a 1080p cost measured on a smaller screen.
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-3d-height="):
			get_viewport().scaling_3d_scale = clampf(arg.get_slice("=", 1).to_float() / size.y, 0.25, 2.0)
	cockpit_view = false
	sim.set_ai_driver("drift", 0.9)
	while warming:
		await get_tree().process_frame
	# --bench-overlay runs with the performance overlay up (D-198), to
	# measure what it costs.
	var overlay_on := "--bench-overlay" in OS.get_cmdline_user_args()
	hud.perf_overlay.visible = overlay_on
	var rid := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(rid, true)
	var frames := PackedFloat32Array()
	var gpu := PackedFloat32Array()
	var shot: Image = null
	var h0: Dictionary = sim.hud()
	var laps_before: int = int(h0.get("runs", 0)) + int(h0.get("invalid_runs", 0))
	var lap_done := false
	# Memory (D-128): the largest figures seen, sampled twice a second.
	var mem_peak := {"ws": 0.0, "video_local": 0.0, "godot_video": 0.0, "textures": 0.0, "buffers": 0.0}
	# The first reading opens Windows' GPU counters, which takes about
	# 200 ms: done before the clock starts.
	_sample_memory(mem_peak)
	var next_mem := 0.5
	# What the sampling itself costs (D-184): worst ms, total ms, count.
	var mem_cost := [0.0, 0.0, 0]
	var soak := "--bench-soak" in OS.get_cmdline_user_args()
	# Spike log (D-184): per measured frame, what the main thread, the GPU,
	# the scripts and the process did, from the core's counters.
	var per_ms := _thread_cpu_per_ms()
	# Off unless --bench-spikes (D-186): reading the counters every frame
	# raised the 1% low by about 0.6 ms on Low, so a default run measures
	# the game, not the log. --bench-no-spikes is still accepted.
	var spike_log := "--bench-spikes" in OS.get_cmdline_user_args() and not "--bench-no-spikes" in OS.get_cmdline_user_args()
	proc_timing = spike_log
	var rec := {"ms": PackedFloat32Array(), "gpu": PackedFloat32Array(), "cpu": PackedFloat32Array(),
		"others": PackedFloat32Array(), "scripts": PackedFloat32Array(),
		"render_cpu": PackedFloat32Array(), "reads": PackedInt32Array(), "read_kb": PackedFloat32Array(),
		"faults": PackedInt32Array(), "objects": PackedInt32Array(), "pipes": PackedInt32Array(), "t": PackedFloat32Array(),
		"core": PackedFloat32Array(), "views": PackedFloat32Array(), "hud": PackedFloat32Array(), "audio": PackedFloat32Array()}
	var c_last: Dictionary = sim.frame_counters()
	var objects_last := int(Performance.get_monitor(Performance.OBJECT_COUNT))
	var began := Time.get_ticks_usec()
	var last := began
	var hitches: Array = []
	var skip_next := false
	var last_pipes := _pipeline_compiles()
	var pipes_at_start := last_pipes
	var pipes_at_5 := -1
	var slow_frames_compiling := 0
	while Time.get_ticks_usec() - began < limit * 1_000_000 and not lap_done:
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		var t := (now - began) / 1.0e6
		if t >= next_mem:
			next_mem = t + 0.5
			var m0 := Time.get_ticks_usec()
			_sample_memory(mem_peak)
			var m_ms := (Time.get_ticks_usec() - m0) / 1000.0
			mem_cost[0] = maxf(mem_cost[0], m_ms)
			mem_cost[1] += m_ms
			mem_cost[2] += 1
		var h: Dictionary = sim.hud()
		# --bench-soak keeps driving to --bench-seconds past the lap's end
		# (a long run, for faults that take minutes to show).
		lap_done = int(h.get("runs", 0)) + int(h.get("invalid_runs", 0)) > laps_before and not soak
		# The bench's own picture: read back now, written to disk after the run,
		# and the frame that paid for the read-back left out of the figures (a
		# player never pays it).
		var skip := false
		if t > 16.0 and shot == null:
			shot = get_viewport().get_texture().get_image()
			skip = true
		# Godot's compile counters are read only on slow frames and at 5 s,
		# not every frame (D-133).
		var ms := (now - last) / 1000.0
		var c: Dictionary = sim.frame_counters() if spike_log else c_last
		var objects := int(Performance.get_monitor(Performance.OBJECT_COUNT)) if spike_log else 0
		var pipes := last_pipes
		if ms > 8.0 or (t > 5.0 and pipes_at_5 < 0):
			pipes = _pipeline_compiles()
		if t > 5.0 and not skip_next and spike_log:
			var cpu_ms: float = (c.thread_cpu - c_last.thread_cpu) / per_ms
			rec.t.append(t)
			rec.ms.append(ms)
			rec.gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid))
			rec.cpu.append(cpu_ms)
			rec.others.append(maxf((c.process_cpu - c_last.process_cpu) / per_ms - cpu_ms, 0.0))
			rec.scripts.append(proc_us.get("total", 0) / 1000.0)
			for part in ["core", "views", "hud", "audio"]:
				rec[part].append(proc_us.get(part, 0) / 1000.0)
			rec.render_cpu.append(RenderingServer.viewport_get_measured_render_time_cpu(rid) + RenderingServer.get_frame_setup_time_cpu())
			rec.reads.append(c.read_ops - c_last.read_ops)
			rec.read_kb.append((c.read_bytes - c_last.read_bytes) / 1024.0)
			rec.faults.append(c.page_faults - c_last.page_faults)
			rec.objects.append(objects - objects_last)
			rec.pipes.append(pipes - last_pipes)
		c_last = c
		objects_last = objects
		if t > 5.0 and pipes_at_5 < 0:
			pipes_at_5 = pipes
		if t > 5.0 and not skip_next:
			if ms > 8.0 and pipes > last_pipes:
				slow_frames_compiling += 1
			frames.append(ms)
			gpu.append(RenderingServer.viewport_get_measured_render_time_gpu(rid))
		if ms > HITCH_MS and not skip_next:
			hitches.append("%.1f s: %.0f ms (scripts %.0f ms, GPU %.0f ms), %d pipelines compiled%s" % [t, ms,
					Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
					RenderingServer.viewport_get_measured_render_time_gpu(rid), pipes - last_pipes,
					"" if t > 5.0 else " (before measuring)"])
		skip_next = skip
		last_pipes = pipes
		last = Time.get_ticks_usec() if skip else now
	if shot != null:
		DirAccess.make_dir_recursive_absolute("user://bench")
		shot.save_jpg("user://bench/render_%s.jpg" % preset.to_lower())
	var seconds := (Time.get_ticks_usec() - began) / 1.0e6
	var sorted := frames.duplicate()
	sorted.sort()
	var n := maxi(sorted.size(), 1)
	var total := 0.0
	for f in sorted:
		total += f
	var count := maxi(n / 100, 1)
	var worst_1 := 0.0
	for k in range(maxi(n - count, 0), sorted.size()):
		worst_1 += sorted[k]
	var gpu_total := 0.0
	for g in gpu:
		gpu_total += g
	# With a frame cap (D-187): frames that missed it by more than 1 ms, and
	# what the main thread worked per frame, which the cap hides.
	var cap_ms := 1000.0 / Engine.max_fps if Engine.max_fps > 0 else 0.0
	var misses := 0
	if cap_ms > 0.0:
		for f in sorted:
			if f > cap_ms + 1.0:
				misses += 1
	var cpu_sorted: PackedFloat32Array = rec.cpu.duplicate()
	cpu_sorted.sort()
	var cpu_med: float = cpu_sorted[cpu_sorted.size() / 2] if cpu_sorted.size() > 0 else -1.0
	var cpu_p99: float = cpu_sorted[mini(cpu_sorted.size() * 99 / 100, cpu_sorted.size() - 1)] if cpu_sorted.size() > 0 else -1.0
	var status: Dictionary = sim.status()
	var scale: float = get_viewport().scaling_3d_scale
	var r := {
		"preset": preset,
		"window": "%dx%d" % [size.x, size.y],
		"render_scale": scale,
		"render_3d": "%dx%d" % [roundi(size.x * scale), roundi(size.y * scale)],
		"smoke": settings.get_value("display/smoke"),
		"frames": sorted.size(),
		"mean_ms": total / n,
		"fps": 1000.0 * n / maxf(total, 1e-6),
		"low1_ms": worst_1 / count,
		"low1_fps": 1000.0 * count / maxf(worst_1, 1e-6),
		"worst_ms": sorted[sorted.size() - 1] if sorted.size() > 0 else 0.0,
		"gpu_ms": gpu_total / maxf(gpu.size(), 1),
		"frame_cap": Engine.max_fps,
		"cap_ms": cap_ms,
		"cap_misses": misses,
		"cpu_med": cpu_med,
		"cpu_p99": cpu_p99,
		"tick_us": status.get("step_mean_us", 0.0),
		"tick_worst_us": status.get("step_worst_us", 0.0),
		"seconds": seconds,
		"lap_finished": lap_done,
		"hitches": hitches,
		"warm_up": warm_up_report,
		"pipelines_loading": pipes_at_5 - pipes_at_start,
		"pipelines_driving": _pipeline_compiles() - pipes_at_5,
		"slow_frames_compiling": slow_frames_compiling,
	}
	proc_timing = false
	r.merge(_spike_report(rec, count))
	if overlay_on:
		r["overlay_cost_ms"] = "%.3f ms a frame (its own script work, smoothed); overlay 1%% low %.1f ms" % [hud.perf_overlay.cost_us / 1000.0, hud.perf_overlay.low_ms()]
		print("render bench: overlay costs %.3f ms a frame" % (hud.perf_overlay.cost_us / 1000.0))
		# And the Shift+F6 report, as a player would save it.
		_save_perf_report()
		hud.perf_overlay.visible = false
	r["mem_sample_ms"] = "worst %.2f ms, mean %.2f ms over %d samples" % [mem_cost[0], mem_cost[1] / maxf(mem_cost[2], 1), mem_cost[2]]
	print("render bench %s memory sampling: %s" % [preset, r.mem_sample_ms])
	for line in r.spikes:
		print("render bench %s spike: %s" % [preset, line])
	print("render bench %s spikes: %s" % [preset, r.spike_causes])
	for line in hitches:
		print("render bench %s hitch: %s" % [preset, line])
	print("render bench %s pipelines: %d compiled in the first 5 s, %d while measured, %d frames over 8 ms compiling" % [
		preset, r.pipelines_loading, r.pipelines_driving, r.slow_frames_compiling])
	_sample_memory(mem_peak)
	var pm: Dictionary = sim.process_memory()
	var mb := 1.0 / 1048576.0
	r["ram_mb"] = float(pm.get("working_set", 0)) * mb
	r["ram_peak_mb"] = mem_peak.ws * mb
	r["vram_godot_mb"] = mem_peak.godot_video * mb
	r["vram_textures_mb"] = mem_peak.textures * mb
	r["vram_buffers_mb"] = mem_peak.buffers * mb
	r["vram_driver_mb"] = mem_peak.video_local * mb
	# With a software renderer (no video memory of its own, as on a CI
	# runner) the video memory sits in the process's RAM: take it out so
	# the RAM figure means the same on every machine.
	r["software_gpu"] = mem_peak.video_local == 0.0
	r["ram_excl_video_mb"] = r.ram_peak_mb - (r.vram_godot_mb if r.software_gpu else 0.0)
	r["textures"] = _largest_textures(8)
	# Godot's own allocations (0 where the build does not track them).
	r["godot_static_mb"] = float(OS.get_static_memory_peak_usage()) * mb
	print("render bench %s memory: Godot's own allocations peak %.0f MB" % [preset, r.godot_static_mb])
	print("render bench %s memory: RAM peak %.0f MB (%.0f MB without video memory), video memory %.0f MB by Godot's count (textures %.0f, buffers %.0f), %.0f MB by the driver's" % [
		preset, r.ram_peak_mb, r.ram_excl_video_mb, r.vram_godot_mb, r.vram_textures_mb, r.vram_buffers_mb, r.vram_driver_mb])
	print("render bench %s: %d frames, 3D at %s, mean %.2f ms (%.0f fps), 1%% low %.2f ms (%.0f fps), worst %.2f ms, GPU %.2f ms, physics tick %.0f us, %s after %.0f s" % [
		preset, r.frames, r.render_3d, r.mean_ms, r.fps, r.low1_ms, r.low1_fps, r.worst_ms, r.gpu_ms, r.tick_us,
		"lap finished" if lap_done else "lap not finished", seconds])
	sim.stop_session()
	return r


# The main thread's CPU counter per millisecond (D-184): cycles of the
# time-stamp counter on Windows, which run at a fixed rate whatever the
# core's clock, or nanoseconds on Linux. Measured over three 20 ms busy
# loops, keeping the highest (a loop that lost the CPU reads low).
func _thread_cpu_per_ms() -> float:
	if sim.frame_counters().get("thread_unit", "") == "ns":
		return 1.0e6
	var best := 0.0
	for i in 3:
		var a: Dictionary = sim.frame_counters()
		var t0 := Time.get_ticks_usec()
		while Time.get_ticks_usec() - t0 < 20000:
			pass
		var b: Dictionary = sim.frame_counters()
		best = maxf(best, (b.thread_cpu - a.thread_cpu) / ((Time.get_ticks_usec() - t0) / 1000.0))
	return maxf(best, 1.0)


static func _median(values) -> float:
	if values.is_empty():
		return 0.0
	var v = values.duplicate()
	v.sort()
	return v[v.size() / 2]


# The frames that make the 1 % low (the slowest `count`), each with what
# went on in it, and the causes counted (D-184). A frame's excess over the
# median frame is put down to the first of these that explains at least
# half of it:
#   compile     a render pipeline was compiled
#   file read   the process read from a file or device
#   page faults ten times the median number of page faults or more
#   objects     a hundred or more objects made or freed (Godot has no
#               garbage collector: GDScript counts references, the core is
#               Rust; this is the nearest thing)
#   scripts     main.gd's own frame work, timed in _process, above its median
#   main thread the main thread's CPU time above its median (engine work:
#               scene, culling, draw calls)
#   GPU         GPU time above its median
#   waiting     none of these: the main thread was off the CPU, waiting
#               on the driver or descheduled by the OS
func _spike_report(rec: Dictionary, count: int) -> Dictionary:
	var n: int = rec.ms.size()
	if n == 0:
		return {"spikes": [], "spike_causes": {}, "spike_medians": ""}
	var med := {}
	for key in ["ms", "gpu", "cpu", "others", "scripts", "render_cpu", "core", "views", "hud", "audio"]:
		med[key] = _median(rec[key])
	var faults_med := _median(rec.faults)
	var order: Array = range(n)
	order.sort_custom(func(a: int, b: int) -> bool: return rec.ms[a] > rec.ms[b])
	var causes := {}
	var lines: Array = []
	for k in mini(count, n):
		var i: int = order[k]
		var excess: float = rec.ms[i] - med.ms
		var half := excess * 0.5
		var cause := "waiting"
		if rec.pipes[i] > 0:
			cause = "compile"
		elif rec.reads[i] > 0:
			cause = "file read"
		elif rec.faults[i] >= maxf(10.0 * faults_med, 50.0):
			cause = "page faults"
		elif absi(rec.objects[i]) >= 100:
			cause = "objects"
		elif rec.scripts[i] - med.scripts >= half:
			cause = "scripts"
		elif rec.cpu[i] - med.cpu >= half:
			cause = "main thread"
		elif rec.gpu[i] - med.gpu >= half:
			cause = "GPU"
		causes[cause] = causes.get(cause, 0) + 1
		if lines.size() < 25:
			lines.append("%.2f s: %.2f ms (+%.2f): %s; main thread CPU %.2f ms, other threads %.2f, main script %.2f (core %.2f, views %.2f, HUD %.2f, audio %.2f), render CPU %.2f, GPU %.2f; %d reads (%.0f kB), %d page faults, %+d objects, %d pipelines" % [
				rec.t[i], rec.ms[i], excess, cause, rec.cpu[i], rec.others[i], rec.scripts[i], rec.core[i], rec.views[i],
				rec.hud[i], rec.audio[i], rec.render_cpu[i], rec.gpu[i], rec.reads[i], rec.read_kb[i],
				rec.faults[i], rec.objects[i], rec.pipes[i]])
	var medians := "frame %.2f ms, main thread CPU %.2f, other threads %.2f, main script %.2f (core %.2f, views %.2f, HUD %.2f, audio %.2f), render CPU %.2f, GPU %.2f, %d page faults" % [
		med.ms, med.cpu, med.others, med.scripts, med.core, med.views, med.hud, med.audio, med.render_cpu, med.gpu, int(faults_med)]
	return {"spikes": lines, "spike_causes": causes, "spike_medians": medians}


# Render pipelines compiled so far, of every kind.
func _pipeline_compiles() -> int:
	var n := 0
	for kind in [RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_CANVAS,
			RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_MESH,
			RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SURFACE,
			RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_DRAW,
			RenderingServer.RENDERING_INFO_PIPELINE_COMPILATIONS_SPECIALIZATION]:
		n += RenderingServer.get_rendering_info(kind)
	return n


# Largest figures so far into `peak`: the process working set and the
# driver's video memory from the OS, Godot's own video memory count.
func _sample_memory(peak: Dictionary) -> void:
	var pm: Dictionary = sim.process_memory()
	peak.ws = maxf(peak.ws, float(pm.get("peak_working_set", 0)))
	peak.video_local = maxf(peak.video_local, float(pm.get("video_local", 0)))
	peak.godot_video = maxf(peak.godot_video, float(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)))
	peak.textures = maxf(peak.textures, float(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TEXTURE_MEM_USED)))
	peak.buffers = maxf(peak.buffers, float(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_BUFFER_MEM_USED)))


# The `count` largest textures the scene uses, as "WxH, N MB, where":
# from every material, sky and particle in the tree, at 4 bytes a pixel
# plus a third for mipmaps (an estimate: compressed formats take less).
# Godot 4 offers scripts no list of the textures the renderer holds, so
# render targets and shadow maps are not in it.
func _largest_textures(count: int) -> Array:
	var seen := {}
	var stack: Array = [get_tree().root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		stack.append_array(node.get_children())
		var mats: Array = []
		if node is GeometryInstance3D and node.material_override:
			mats.append(node.material_override)
		if node is MeshInstance3D and node.mesh:
			for i in node.mesh.get_surface_count():
				mats.append(node.get_active_material(i))
		if node is WorldEnvironment and node.environment and node.environment.sky:
			mats.append(node.environment.sky.sky_material)
		for m in mats:
			if m == null:
				continue
			for prop in m.get_property_list():
				var v = m.get(prop.name)
				if v is Texture2D and not seen.has(v):
					seen[v] = "%s.%s" % [m.resource_path.get_file() if m.resource_path != "" else m.get_class(), prop.name]
	var list: Array = []
	for t in seen:
		var bytes := float(t.get_width() * t.get_height() * 4) * 4.0 / 3.0
		list.append([bytes, "%dx%d, %.1f MB, %s" % [t.get_width(), t.get_height(), bytes / 1048576.0, seen[t]]])
	list.sort_custom(func(a, b): return a[0] > b[0])
	var out: Array = []
	for e in list.slice(0, count):
		out.append(e[1])
	return out


# The store page kit (D-129): screenshots and trailer frames from replays;
# see steam_kit.gd and tools\steam_kit.ps1.
var kit_running := false


func _steam_kit(out: String) -> void:
	kit_running = true
	_clear_session()
	_close_overlays()
	_hide_scenery()
	self_testing = true
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	# --kit-preset=NAME renders with that graphics preset (D-132's before
	# and after pictures); the saved settings are not changed.
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--kit-preset="):
			settings.apply_graphics_preset(arg.get_slice("=", 1))
			_apply_settings()
	var kit = SteamKit.new()
	add_child(kit)
	var code: int = await kit.run(sim, camera, out)
	get_tree().quit(code)


# The memory budget check (D-128), for CI: Harrow on High, the computer
# driving, for --bench-seconds (default 60). Prints one line for
# tools\memory_check.ps1 to compare with tools\memory_budget.txt, and exits.
func _memory_check() -> void:
	var limit := 60.0
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--bench-seconds="):
			limit = clampf(arg.get_slice("=", 1).to_float(), 10.0, BENCH_MAX_S)
	var kept: Dictionary = settings.values.duplicate()
	var r: Dictionary = await _bench_one("High", false, limit)
	settings.values = kept
	if r.is_empty():
		get_tree().quit(1)
		return
	print("memory check: ram_mb=%.0f ram_excl_video_mb=%.0f vram_godot_mb=%.0f vram_driver_mb=%.0f software_gpu=%s render_3d=%s frames=%d" % [
		r.ram_peak_mb, r.ram_excl_video_mb, r.vram_godot_mb, r.vram_driver_mb, r.software_gpu, r.render_3d, r.frames])
	for line in r.textures:
		print("memory check texture: ", line)
	get_tree().quit(0)


# --startup-bench=PRESET (D-157): launch to driving. The menu is up when
# _ready ends; then the Tern GT is started on Ridgeline at once (no device
# is opened), and the time is taken when the first frame with the car on
# the track has drawn, after the shader warm-up. Times are from the
# engine's start; tools/startup_bench.ps1 adds the launch before it and
# reads the disk traffic while the game waits 3 s before quitting.
func _startup_bench(preset: String) -> void:
	var menu_ms := Time.get_ticks_msec()
	self_testing = true
	if preset.to_lower() == "verylow":
		preset = "Very Low"
	var kept: Dictionary = settings.values.duplicate()
	settings.apply_graphics_preset(preset)
	_close_overlays()
	# A fresh install has no preset saved yet: the first one (D-160).
	var preset_id: String = settings.get_value("menu/ffb_preset")
	if preset_id == "":
		preset_id = sim.list_ids("ffb")[0]
	# Measuring headset slices: start as a player would, after the menu
	# backdrop is up (its ground textures are then made; a drive started the
	# instant the menu shows makes them in the load, about 200 ms).
	if "--vr-slices" in OS.get_cmdline_user_args():
		var waited := 0
		while scenery == null and waited < 600:
			await get_tree().process_frame
			waited += 1
		await get_tree().create_timer(1.0).timeout
	# Frame gaps (D-195): the load, then two seconds of driving.
	load_log = FrameLog.new()
	load_log.start()
	var load_from := Time.get_ticks_usec()
	await _start_driving("hatch_tern_gt", _home_track(), true, true, preset_id, "", false)
	if not sim.is_running():
		printerr("startup bench: session did not start: " + sim.last_error())
		get_tree().quit(1)
		return
	await get_tree().process_frame
	while warming:
		await get_tree().process_frame
	# Headless (no renderer; CI measures the game's own RAM that way, D-160)
	# draws nothing: a processed frame stands for the drawn one.
	if DisplayServer.get_name() == "headless":
		await get_tree().process_frame
	else:
		await RenderingServer.frame_post_draw
	var ready_ms := Time.get_ticks_msec()
	var drive_from := Time.get_ticks_usec()
	var pm: Dictionary = sim.process_memory()
	settings.values = kept
	settings.save()
	# Godot's own count of video memory (D-160): with a software renderer it
	# sits in the process's RAM, so the check can take it out, as D-128's.
	var video_mb := float(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_VIDEO_MEM_USED)) / 1048576.0
	# Printed the moment the car is on track: the startup check (D-160) takes
	# the unix time in this line as the end of the launch.
	print("startup bench %s: menu at %d ms, car on track at %d ms after engine start, unix %.3f, video %.0f MB, RAM peak %.0f MB, disk read %.1f MB, %s" % [
		preset, menu_ms, ready_ms, Time.get_unix_time_from_system(), video_mb,
		float(pm.get("peak_working_set", 0)) / 1048576.0, float(pm.get("disk_read", 0)) / 1048576.0, warm_up_report])
	# Then the frame gaps (D-195), after two seconds of driving.
	await get_tree().create_timer(2.0).timeout
	load_log.stop()
	print("startup bench %s frames, loading: %s" % [preset, load_log.summary_between(load_from, drive_from)])
	print("startup bench %s frames, driving: %s" % [preset, load_log.summary_between(drive_from, 0)])
	for g in load_log.long_gaps(1000.0 / 90.0 * 1.5):
		print("startup bench %s long frame: %s" % [preset, g])
	load_log = null
	await get_tree().create_timer(1.0).timeout
	get_tree().quit(0)


# --track-look=ID (D-143): the computer drifts the Kestrel RC round a track
# from the chase camera (no wheel is opened), with screenshots every 12 s
# to user://bench/look_ID_N.png, for seeing a new track without driving it.
func _track_look(track_id: String) -> void:
	self_testing = true
	_close_overlays()
	await _start_driving("coupe_kestrel_rc", track_id, false, false, settings.get_value("menu/ffb_preset"), "", false)
	sim.set_ai_driver("drift", 0.9)
	cockpit_view = false
	DirAccess.make_dir_recursive_absolute("user://bench")
	for i in 7:
		await get_tree().create_timer(12.0).timeout
		get_viewport().get_texture().get_image().save_png("user://bench/look_%s_%d.png" % [track_id, i + 1])
	print("track look: shots in ", ProjectSettings.globalize_path("user://bench"))
	get_tree().quit(0)


# --battle-check (D-142): a tandem battle on Harrow end to end, with the
# computer driving your car (no wheel is opened): run 1 chasing the
# computer's lead, run 2 leading its chase car, and one more time on a
# tie. Prints each standing; screenshots in user://bench.
func _battle_check() -> void:
	self_testing = true
	battle_check = true
	var kept: Dictionary = settings.values.duplicate()
	settings.set_value("menu/computer_car", 3)
	sim.battle_reset()
	_close_overlays()
	await _start_driving("coupe_kestrel_rc", "harrow_drift_park", false, false, settings.get_value("menu/ffb_preset"), "", false)
	sim.set_ai_driver("drift", 0.9)
	var began := Time.get_ticks_msec()
	var shown := ""
	var shots := 0
	DirAccess.make_dir_recursive_absolute("user://bench")
	while Time.get_ticks_msec() - began < 900000:
		await get_tree().process_frame
		if battle_text != shown:
			shown = battle_text
			print("battle check: %.0f s\n%s" % [(Time.get_ticks_msec() - began) / 1000.0, shown])
			for i in 5:
				await get_tree().process_frame
			shots += 1
			get_viewport().get_texture().get_image().save_png("user://bench/battle_%d.png" % shots)
		var b: Dictionary = sim.battle()
		if (b.outcome == "player" or b.outcome == "computer") and battle_next_ms == 0:
			break
	var b: Dictionary = sim.battle()
	print("battle check: outcome=%s player_chase=%.1f computer_chase=%.1f replays=%d" % [b.outcome, b.player_chase, b.computer_chase, b.replays])
	settings.values = kept
	settings.save()
	get_tree().quit(0 if b.outcome == "player" or b.outcome == "computer" else 1)


# --wheel-loss-check (D-140): drives on a device that goes nowhere (id
# `null`), unplugs it in software, checks the session stops and the banner
# shows, plugs it back, checks it reconnects, resumes and checks the car
# drives on. Screenshots in user://bench.
func _wheel_loss_check() -> void:
	self_testing = true
	_close_overlays()
	await _start_driving("hatch_tern_gt", "test_track", true, true, settings.get_value("menu/ffb_preset"), "null", false)
	sim.set_ai_driver("grip", 0.8)
	var ok := true
	await get_tree().create_timer(4.0).timeout
	var s: Dictionary = sim.status()
	print("wheel check: before: wheel=%s device=%s speed=%.1f" % [s.get("wheel"), s.get("device_name"), sim.hud().get("speed", 0.0)])
	ok = ok and s.get("wheel") == "connected"
	sim.simulate_wheel_unplug(true)
	await get_tree().create_timer(1.0).timeout
	var tick_a: int = sim.hud().get("tick", 0)
	await get_tree().create_timer(1.0).timeout
	var tick_b: int = sim.hud().get("tick", 0)
	s = sim.status()
	print("wheel check: unplugged: wheel=%s device_open=%s ffb_output=%.3f ticks in 1 s=%d pause_menu=%s banner=%s error=%s" % [
		s.get("wheel"), s.get("device_open"), s.get("ffb_output", 0.0), tick_b - tick_a, pause_menu != null,
		wheel_banner != null and wheel_banner.visible, s.get("error")])
	ok = ok and s.get("wheel") == "lost" and tick_b == tick_a and pause_menu != null and not s.get("device_open")
	DirAccess.make_dir_recursive_absolute("user://bench")
	get_viewport().get_texture().get_image().save_png("user://bench/wheel_lost.png")
	# Resume asked for while it is gone: nothing moves.
	if pause_menu:
		pause_menu.resume_requested.emit()
	await get_tree().create_timer(0.5).timeout
	ok = ok and sim.hud().get("tick", 0) == tick_b
	sim.simulate_wheel_unplug(false)
	await get_tree().create_timer(1.5).timeout
	s = sim.status()
	print("wheel check: plugged back: wheel=%s device=%s ffb preset=%s pause_menu=%s" % [
		s.get("wheel"), s.get("device_name"), sim.ffb_config().get("id", ""), pause_menu != null])
	ok = ok and s.get("wheel") == "reconnected" and s.get("device_open")
	get_viewport().get_texture().get_image().save_png("user://bench/wheel_back.png")
	if pause_menu:
		pause_menu.resume_requested.emit()
	var tick_c: int = sim.hud().get("tick", 0)
	await get_tree().create_timer(2.0).timeout
	s = sim.status()
	var moved: int = sim.hud().get("tick", 0) - tick_c
	print("wheel check: resumed: wheel=%s ticks in 2 s=%d speed=%.1f banner=%s" % [
		s.get("wheel"), moved, sim.hud().get("speed", 0.0), wheel_banner.visible if wheel_banner else false])
	ok = ok and s.get("wheel") == "connected" and moved > 1500
	print("wheel check: ", "PASS" if ok else "FAIL")
	get_tree().quit(0 if ok else 1)


# --championship-check (D-139): the championship screen, then its Harrow
# race end to end with the computer driving your car at pace 0.9 against
# the computer car at the slider's pace, then the screen with the result.
# Uses a save of its own, with the first event already run.
func _championship_check() -> void:
	self_testing = true
	var path := ProjectSettings.globalize_path("user://championship_check.txt")
	# --champ-match: a best lap on file (from an earlier check run) and the
	# computer's pace matched to it.
	var matching := "--champ-match" in OS.get_cmdline_user_args()
	var f := FileAccess.open(path, FileAccess.WRITE)
	# --champ-tandem: both races already run, so the tandem is next, with
	# your car drifting.
	var tandem := "--champ-tandem" in OS.get_cmdline_user_args()
	# --champ-brackenfold (D-146): the first three events already run, so
	# the Brackenfold tandem in the Kestrel RC is next.
	var brackenfold := "--champ-brackenfold" in OS.get_cmdline_user_args()
	if brackenfold:
		tandem = true
	f.store_string("qts-championship 1\nresult 0 18 25 Lost: set by the check\n" + ("best hatch_tern_gt__harrow_drift_park 72.553\n" if matching else "") + ("result 1 25 18 Won: set by the check\n" if tandem else "") + ("result 2 25 18 Won: set by the check\n" if brackenfold else ""))
	f.close()
	sim.championship_open(path)
	var kept: Dictionary = settings.values.duplicate()
	settings.set_value("championship/match_best", matching)
	settings.set_value("menu/car", "hatch_tern_gt")
	_show_championship("")
	for i in 3:
		await get_tree().process_frame
	DirAccess.make_dir_recursive_absolute("user://bench")
	get_viewport().get_texture().get_image().save_png("user://bench/championship_before.png")
	champ_screen._on_start()
	sim.set_ai_driver("drift" if tandem else "grip", 0.9)
	var began := Time.get_ticks_msec()
	# A tandem battle is two runs, each an out lap and a judged lap.
	var limit_ms := 700000 if tandem else 400000
	while champ_screen == null and Time.get_ticks_msec() - began < limit_ms:
		await get_tree().process_frame
	if champ_screen == null:
		print("championship check: no result after %d s; battle %s" % [limit_ms / 1000, sim.battle()])
		get_tree().quit(1)
		return
	for i in 3:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png("user://bench/championship_after.png")
	print("championship check: result\n", champ_screen.last_result)
	print("championship check: save\n", FileAccess.get_file_as_string(path))
	print("championship check: shots in ", ProjectSettings.globalize_path("user://bench"))
	settings.values = kept
	settings.save()
	get_tree().quit(0)


# One plain-text file a tester can send back: the machine, then one block
# per preset.
func _write_bench_results(results: Array, low_end: bool) -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var dir := "user://bench"
	if OS.has_feature("template"):
		dir = OS.get_executable_path().get_base_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("render_bench_%s.txt" % stamp)
	var mem: Dictionary = OS.get_memory_info()
	var lines: Array = [
		"%s render bench, version %s" % [sim.product_name(), sim.version()],
		"date        %s" % Time.get_datetime_string_from_system(),
		"OS          %s %s" % [OS.get_name(), OS.get_version()],
		"CPU         %s, %d threads" % [OS.get_processor_name(), OS.get_processor_count()],
		"RAM         %.1f GB" % (float(mem.get("physical", 0)) / 1073741824.0),
		"GPU         %s (%s)" % [RenderingServer.get_video_adapter_name(), RenderingServer.get_video_adapter_vendor()],
		"driver      %s" % ", ".join(OS.get_video_adapter_driver_info()),
		"API         %s %s" % [RenderingServer.get_current_rendering_driver_name(), RenderingServer.get_video_adapter_api_version()],
		"mode        %s" % ("low-end (3D capped at 1280x720)" if low_end else "normal"),
		"run         the computer drives %s in the Kestrel RC from a standing start; frames from 5 s in" % ("Harrow" if _bench_track() == "harrow_drift_park" else _bench_track()),
		"",
	]
	for r in results:
		lines.append("[%s]" % r.preset)
		lines.append("window      %s, 3D drawn at %s (render scale %.2f), smoke %d" % [r.window, r.render_3d, r.render_scale, r.smoke])
		lines.append("frames      %d over %.0f s, %s" % [r.frames, r.seconds, "lap finished" if r.lap_finished else "lap not finished"])
		lines.append("frame time  mean %.2f ms (%.0f fps), 1%% low %.2f ms (%.0f fps), worst %.2f ms" % [r.mean_ms, r.fps, r.low1_ms, r.low1_fps, r.worst_ms])
		lines.append("GPU time    mean %.2f ms per frame, busy %.0f%% of the time" % [r.gpu_ms, 100.0 * r.gpu_ms * r.fps / 1000.0])
		lines.append("frame cap   %s" % ("%d fps" % r.frame_cap if r.frame_cap > 0 else "none"))
		if r.frame_cap > 0:
			lines.append("cap misses  frames over %.1f ms  %d of %d (%.2f %%); main-thread CPU per frame median %.2f ms, 99th percentile %.2f ms" % [
				r.cap_ms + 1.0, r.cap_misses, r.frames, 100.0 * r.cap_misses / maxf(r.frames, 1), r.cpu_med, r.cpu_p99])
		lines.append("physics     tick mean %.0f us, worst %.0f us (budget 1000 us)" % [r.tick_us, r.tick_worst_us])
		lines.append("warm-up     %s" % r.warm_up)
		lines.append("pipelines   %d more compiled in the first 5 s, %d while measured" % [r.pipelines_loading, r.pipelines_driving])
		lines.append("hitches     %d over %.0f ms" % [r.hitches.size(), HITCH_MS])
		for hl in r.hitches:
			lines.append("  hitch     %s" % hl)
		lines.append("1%% low     causes of its %d frames: %s" % [maxi(r.frames / 100, 1), r.spike_causes])
		lines.append("medians     %s" % r.spike_medians)
		lines.append("mem sample  %s (the bench's own, twice a second)" % r.mem_sample_ms)
		if r.has("overlay_cost_ms"):
			lines.append("overlay     %s (D-198)" % r.overlay_cost_ms)
		for sl in r.spikes:
			lines.append("  spike     %s" % sl)
		lines.append("RAM       working set peak %.0f MB, %.0f MB at the end; Godot's own allocations peak %.0f MB" % [r.ram_peak_mb, r.ram_mb, r.godot_static_mb])
		lines.append("video mem   %.0f MB by Godot's count (textures %.0f, buffers %.0f), %.0f MB by the driver's%s" % [
			r.vram_godot_mb, r.vram_textures_mb, r.vram_buffers_mb, r.vram_driver_mb,
			" (software renderer: in RAM)" if r.software_gpu else ""])
		for t in r.textures:
			lines.append("  texture   %s" % t)
		lines.append("")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string("\n".join(lines))
		f.close()
	return ProjectSettings.globalize_path(path)


func _fatal(message: String) -> void:
	var label := Label.new()
	label.text = message
	label.set_anchors_preset(Control.PRESET_CENTER)
	var layer := CanvasLayer.new()
	layer.add_child(label)
	add_child(layer)
	push_error(message)


# The title screen is where every other screen returns to.
func _show_menu() -> void:
	_end_input_delay_test()
	champ_index = -1
	_end_ffb_ab()
	_clear_session()
	_close_overlays()
	_show_scenery()
	title = Title.new()
	title.setup(sim)
	title.drive_requested.connect(_show_select)
	title.championship_requested.connect(_show_championship.bind(""))
	title.replays_requested.connect(_show_replays)
	title.controls_requested.connect(_show_input_setup)
	title.settings_requested.connect(_show_settings)
	title.records_requested.connect(_show_records)
	_show_overlay(title)


# The offline championship (D-139). `result_text` tells how the event just
# driven went.
func _show_championship(result_text: String) -> void:
	champ_index = -1
	_close_overlays()
	_show_scenery()
	champ_screen = ChampionshipScreen.new()
	champ_screen.setup(sim, settings, result_text)
	champ_screen.start_requested.connect(_start_championship_event)
	champ_screen.back_requested.connect(_show_menu)
	_show_overlay(champ_screen)


func _start_championship_event(index: int, car_id: String, pace: float, note: String, mistakes: float = 0.0) -> void:
	champ_mistakes = mistakes
	var event: Dictionary = sim.championship().events[index]
	var device := ""
	# A check (the computer driving) never opens a real wheel: it would turn
	# the player's wheel with the computer's forces.
	if not self_testing:
		for d in sim.ffb_devices():
			if d.force_feedback:
				device = d.id
				break
	_close_overlays()
	sim.battle_reset()
	champ_index = index
	champ_kind = event.kind
	champ_pace = pace
	champ_note = note
	await _start_driving(car_id, event.track, settings.get_value("menu/auto_clutch"), settings.get_value("menu/auto_shift"), settings.get_value("menu/ffb_preset"), device, false)


# Ends the championship event once the core has a result: the race is
# finished, or the tandem lap judged.
func _check_championship() -> void:
	if champ_index < 0:
		return
	var text := ""
	if champ_kind == "race":
		var race: Dictionary = sim.race()
		if not race.get("finished", false):
			return
		sim.championship_record_race(champ_index, session_car)
		text = _race_report(race)
	else:
		# The tandem battle decides it (D-142), in _check_battle.
		return
	_clear_session()
	_show_championship(text)


# The tandem battle (D-142). Each run ends when the chase car's lap is
# judged; the core records it and decides the battle. Run 2, or both runs
# again after a tie, follow after a few seconds with the standing shown.
const BATTLE_PAUSE_MS := 6000


func _check_battle() -> void:
	if not battle_mode or sim == null:
		return
	if battle_next_ms > 0:
		if Time.get_ticks_msec() < battle_next_ms:
			return
		battle_next_ms = 0
		var b: Dictionary = sim.battle()
		if champ_index >= 0 and (b.outcome == "player" or b.outcome == "computer"):
			sim.championship_record_battle(champ_index)
			_clear_session()
			_show_championship(battle_text)
		elif b.outcome != "player" and b.outcome != "computer":
			_restart_session()
			# A check (the battle or championship check) drives every run
			# with the computer.
			if battle_check or self_testing:
				sim.set_ai_driver("drift", 0.9)
		return
	if battle_run_done or not sim.is_running():
		return
	var d: Dictionary = sim.drift()
	if not d.get("has_tandem", false) or d.tandem.get("laps", 0) < 1:
		return
	battle_run_done = true
	var b: Dictionary = sim.battle_record(d.tandem.lap_total)
	battle_text = _battle_report(b)
	if hud:
		hud.drift_hud.show_battle(battle_text, d)
	if b.outcome == "" or b.outcome == "one more time" or champ_index >= 0:
		battle_next_ms = Time.get_ticks_msec() + BATTLE_PAUSE_MS


func _battle_report(b: Dictionary) -> String:
	var lines: Array[String] = []
	var you := "your chase %.1f" % b.player_chase if b.player_chase >= 0.0 else ""
	match b.outcome:
		"":
			lines.append("BATTLE run 1: %s. Run 2 next: you lead, the computer chases." % you)
		"one more time":
			lines.append("BATTLE tied within 1 point: one more time (%d). Run 1 next." % b.replays)
		_:
			lines.append("BATTLE: you win" if b.outcome == "player" else "BATTLE: the computer wins")
			lines.append("%s, the computer's chase %.1f" % [you, b.computer_chase])
	return "\n".join(lines)


func _race_report(race: Dictionary) -> String:
	var lines: Array[String] = []
	var who: String = race.winner
	lines.append("You won." if who == "player" else ("Dead heat." if who == "dead heat" else "The computer won."))
	for side in [["You", "player"], ["Computer", "computer"]]:
		var laps: PackedFloat64Array = race[side[1] + "_laps"]
		var parts: Array[String] = []
		for t in laps:
			parts.append(ChampionshipScreen._clock(t))
		var total: float = race[side[1] + "_time"]
		lines.append("%s: %s, laps %s%s" % [side[0],
			ChampionshipScreen._clock(total) if total >= 0.0 else "did not finish",
			", ".join(parts),
			", %d off the limits (+5 s each)" % race[side[1] + "_invalid"] if race[side[1] + "_invalid"] > 0 else ""])
	lines.append("Computer pace %.2f. %s" % [champ_pace, champ_note])
	return "\n".join(lines)


func _show_select() -> void:
	_close_overlays()
	menu = Menu.new()
	menu.setup(sim, settings)
	menu.drive_requested.connect(func(car_id: String, track_id: String, auto_clutch: bool, auto_shift: bool, ffb_preset: String, device_id: String, direct_steering: bool) -> void:
		sim.battle_reset()
		_start_driving(car_id, track_id, auto_clutch, auto_shift, ffb_preset, device_id, direct_steering))
	menu.back_requested.connect(_show_menu)
	menu.drift_school_requested.connect(_start_drift_school)
	menu.ffb_ab_requested.connect(_start_ffb_ab)
	menu.input_delay_requested.connect(_start_input_delay_test)
	_show_overlay(menu)


# Builds the scenery for the title screen once: the circuit if it is
# there, otherwise the first track.
func _show_scenery() -> void:
	if scenery or sim.is_running():
		return
	# Built after the menu's first frame (D-157): the menu shows half a
	# second sooner, and a drive started at once never builds a backdrop
	# it would throw away.
	await get_tree().process_frame
	# Not under the store kit (D-199): built a frame late, the backdrop
	# would stand in the replays' world, its trees in the shots.
	if scenery or sim.is_running() or kit_running:
		return
	var tracks: PackedStringArray = sim.list_ids("tracks")
	var cars: PackedStringArray = sim.list_ids("cars")
	if tracks.is_empty() or cars.is_empty():
		return
	var track: String = "ridgeline_circuit" if "ridgeline_circuit" in tracks else tracks[0]
	if not sim.load_scenery(cars[0], track):
		return
	scenery = World.new()
	add_child(scenery)
	scenery.build(sim)
	var paths: Array = sim.track_paths()
	scenery_points = paths[0].points if not paths.is_empty() else PackedVector3Array()
	scenery_s = 0.0
	scenery_aim = Vector3.ZERO


func _hide_scenery() -> void:
	if scenery:
		scenery.queue_free()
		scenery = null
	_drop_retired_scenery()


# Loading a drive (D-195): the menu backdrop is hidden, not freed, until the
# new world is built. Freeing it first freed its materials' shaders too, and
# the new world, made of the same materials, compiled them again: 170-210 ms
# frames, two of them, at the start of every load.
var retired_scenery = null


func _retire_scenery() -> void:
	if scenery:
		scenery.visible = false
		_drop_retired_scenery()
		retired_scenery = scenery
		scenery = null


func _drop_retired_scenery() -> void:
	if retired_scenery:
		retired_scenery.queue_free()
		retired_scenery = null


# The title camera flies along the track 30 m up and to the side, looking
# ahead down the road.
func _fly_scenery(delta: float) -> void:
	var n := scenery_points.size()
	if n < 3:
		return
	scenery_s = fmod(scenery_s + delta * 9.0, float(n))
	var at := _scenery_point(scenery_s)
	var ahead := _scenery_point(scenery_s + 40.0)
	var along := (ahead - at)
	along.y = 0.0
	along = along.normalized() if along.length() > 0.01 else Vector3.FORWARD
	var side := Vector3(along.z, 0.0, -along.x)
	# Height from the road averaged over a long stretch, so the camera does
	# not ride every bump and kerb of the track's profile.
	var height := 0.0
	for k in range(-30, 31, 3):
		height += _scenery_point(scenery_s + k).y
	height /= 21.0
	var goal := Vector3(at.x, height, at.z) + side * 25.0 + Vector3.UP * 22.0
	var aim := Vector3(ahead.x, height + 2.0, ahead.z)
	# Ease toward the goal rather than snapping to it: a steady drone shot.
	var blend := 1.0 - exp(-1.5 * delta)
	if scenery_aim == Vector3.ZERO:
		camera.global_position = goal
		scenery_aim = aim
	camera.global_position = camera.global_position.lerp(goal, blend)
	scenery_aim = scenery_aim.lerp(aim, blend)
	camera.look_at(scenery_aim, Vector3.UP)
	camera.fov = 60.0


# A point on the scenery path at a fractional index, interpolated and
# wrapped round the loop.
func _scenery_point(s_index: float) -> Vector3:
	var n := scenery_points.size()
	var s_wrapped := fposmod(s_index, float(n))
	# Rounding can give exactly n: wrap the index as well.
	var i := int(s_wrapped) % n
	return scenery_points[i].lerp(scenery_points[(i + 1) % n], clampf(s_wrapped - int(s_wrapped), 0.0, 1.0))


# Removes the title, selection, pause and results screens.
func _close_overlays() -> void:
	_close_menu()
	for node in [title, pause_menu, results, champ_screen]:
		if node:
			node.queue_free()
	champ_screen = null
	title = null
	pause_menu = null
	results = null


func _close_menu() -> void:
	if menu:
		menu.remember_choices()
		menu.queue_free()
		menu = null


func _show_wizard() -> void:
	var wizard = Wizard.new()
	wizard.setup(sim, reader, settings)
	wizard.closed.connect(func() -> void: wizard.queue_free())
	wizard.test_drive_requested.connect(_wizard_test_drive.bind(wizard))
	_show_overlay(wizard)


# The wizard's test drive (D-131): TEST_DRIVE_S on Ridgeline in the car last
# picked, force feedback on, then back to the wizard with the clipping the
# core measured (its gain helper, D-123) to set the gain from.
# Ridgeline, or Harrow where it is not shipped (the demo, D-190).
func _home_track() -> String:
	return "ridgeline_circuit" if "ridgeline_circuit" in sim.list_ids("tracks") else "harrow_drift_park"


var test_drive: Dictionary = {}


func _wizard_test_drive(device_id: String, wizard) -> void:
	wizard.visible = false
	wizard.set_process(false)
	var car: String = settings.get_value("menu/car")
	if not car in sim.list_ids("cars"):
		car = sim.list_ids("cars")[0]
	var preset: String = sim.ffb_config().get("id", sim.list_ids("ffb")[0])
	await _start_driving(car, _home_track(), true, true, preset, device_id, false)
	if not sim.is_running():
		_end_test_drive(true)
		return
	test_drive = {"wizard": wizard, "ends": Time.get_ticks_msec() + int(wizard.TEST_DRIVE_S * 1000.0)}


# Each frame of a test drive: the countdown, then the result.
func _update_test_drive() -> void:
	if test_drive.is_empty():
		return
	if not sim.is_running():
		_end_test_drive(true)
		return
	var left: float = (test_drive.ends - Time.get_ticks_msec()) / 1000.0
	if hud:
		hud.flash("Test drive: %.0f s left. Drive at a good pace and lean on the car in the corners." % ceilf(maxf(left, 0.0)), 0.5)
	if left <= 0.0:
		_end_test_drive(false)


func _end_test_drive(stopped: bool) -> void:
	var wizard = test_drive.get("wizard")
	var r := {"stopped": stopped}
	if not stopped:
		var st: Dictionary = sim.status()
		r["clip_percent"] = st.get("clip_lap_percent", -1.0)
		r["suggested_gain"] = st.get("suggested_gain", -1.0)
		r["gain"] = sim.ffb_config().get("gain", 0.0)
		r["car_lock_deg"] = sim.car_lock_deg()
	test_drive = {}
	if sim.is_running():
		_clear_session()
		sim.stop_session()
	_close_overlays()
	_show_scenery()
	_show_menu()
	if wizard == null:
		var children := get_children()
		if vr and vr.menu_view:
			children.append_array(vr.menu_view.get_children())
		for child in children:
			if child is Wizard:
				wizard = child
	if wizard:
		wizard.get_parent().move_child(wizard, -1)
		wizard.visible = true
		wizard.set_process(true)
		wizard.test_drive_result(r)


func _show_input_setup() -> void:
	_close_overlays()
	setup = InputSetup.new()
	setup.setup(sim, reader, settings)
	setup.wizard_requested.connect(func() -> void:
		setup.queue_free()
		setup = null
		_show_menu()
		_show_wizard())
	setup.closed.connect(func() -> void:
		setup.queue_free()
		setup = null
		_show_menu())
	_show_overlay(setup)


func _show_replays() -> void:
	_clear_session()
	_close_overlays()
	replay_picker = ReplayPicker.new()
	replay_picker.closed.connect(func() -> void:
		replay_picker.queue_free()
		replay_picker = null
		_show_menu())
	replay_picker.watch_requested.connect(_watch_replay)
	add_child(replay_picker)


func _watch_replay(path: String) -> void:
	_hide_scenery()
	if not sim.replay_open(path):
		replay_picker.show_error(sim.last_error())
		return
	replay_picker.queue_free()
	replay_picker = null
	replay_view = ReplayView.new()
	replay_view.setup(sim, camera)
	replay_view.smoke_quality = settings.get_value("display/smoke")
	replay_view.closed.connect(func() -> void:
		replay_view.close()
		replay_view.queue_free()
		replay_view = null
		_show_replays())
	add_child(replay_view)


func _show_settings() -> void:
	_close_overlays()
	settings_screen = SettingsScreen.new()
	settings_screen.setup(settings)
	settings_screen.closed.connect(func() -> void:
		settings_screen.queue_free()
		settings_screen = null
		_show_menu())
	settings_screen.wizard_requested.connect(func() -> void:
		settings_screen.queue_free()
		settings_screen = null
		_show_menu()
		_show_wizard())
	settings_screen.live_inputs_requested.connect(func() -> void:
		var page = LiveInputs.new()
		page.setup(reader)
		page.layer = settings_screen.layer + 1
		page.closed.connect(func() -> void: page.queue_free())
		_show_overlay(page))
	_show_overlay(settings_screen)


# Every session is recorded from its start; on leaving, the recording is
# written to the replays folder, keeping the newest few.
func _save_session_replay() -> void:
	session_replay = ""
	var frames: int = sim.status().get("replay_frames", 0)
	if frames < MIN_SESSION_REPLAY_S * 1000.0:
		return
	var dir := ProjectSettings.globalize_path("user://replays")
	DirAccess.make_dir_recursive_absolute(dir)
	var stamp := Time.get_datetime_string_from_system().replace(":", "-").replace("T", "_")
	session_replay = dir.path_join("%s_%s_%s.rpl" % [stamp, session_car, session_track])
	sim.replay_stop(session_replay)
	var names := Array(DirAccess.get_files_at(dir)).filter(func(n: String) -> bool: return n.get_extension() == "rpl")
	names.sort()
	while names.size() > KEEP_SESSION_REPLAYS:
		DirAccess.remove_absolute(dir.path_join(names.pop_front()))


func _clear_session() -> void:
	if school_panel:
		school_panel.queue_free()
		school_panel = null
	for node in [world, car_view, ghost_view, opponent_view, skid_marks, tyre_smoke, hud]:
		if node:
			node.queue_free()
	world = null
	car_view = null
	ghost_view = null
	opponent_view = null
	skid_marks = null
	tyre_smoke = null
	hud = null
	if audio:
		audio.stop()
	if sim and sim.is_running():
		# The bench and the checks drive sessions of their own: none of them
		# belongs among the player's replays.
		if not self_testing and ab_panel == null and delay_panel == null:
			_log_input_delay()
			_save_session_replay()
		sim.stop_session()
	telemetry_on = false
	replay_on = false
	paused = false
	# A load still under way stops at its next slice (D-195).
	load_id += 1
	if loading:
		warming = false
	loading = false


func _start_driving(car_id: String, track_id: String, auto_clutch: bool, auto_shift: bool, ffb_preset: String, device_id: String, direct_steering: bool) -> void:
	_load_mark("start")
	device_watch.reset()
	if reader and reader.has_method("reset_session"):
		reader.reset_session()
	# Whatever was driving before goes first (D-138). The bench went from Low
	# straight into High with the Low scene still in the tree and drawn: a
	# second track, car, smoke and HUD, 1.3 ms more GPU work a frame.
	_clear_session()
	# Keep settings changed in the setup screen unless another preset was picked.
	if sim.ffb_config().get("id", "") != ffb_preset:
		sim.ffb_load_preset(ffb_preset)
		settings.apply_ffb(sim)
	if sim.has_method("set_traction_control"):
		sim.set_traction_control(settings.get_value("menu/traction_control"))
	if sim.has_method("set_match_rotation"):
		sim.set_match_rotation(settings.get_value("ffb/match_rotation"))
	if sim.has_method("set_engine_damage"):
		sim.set_engine_damage(settings.get_value("menu/engine_damage"))
	if sim.has_method("set_alignment_damage"):
		sim.set_alignment_damage(settings.get_value("menu/alignment_damage"))
	_retire_scenery()
	_load_mark("cleared")
	if not sim.start_session(car_id, track_id, auto_clutch, auto_shift, ffb_preset):
		if menu:
			menu.show_error(sim.last_error())
		else:
			push_error(sim.last_error())
			_show_menu()
		return
	last_drive = [car_id, track_id, auto_clutch, auto_shift, ffb_preset, device_id, direct_steering]
	# Loaded in slices from here (D-195): the session is held, and the frames
	# keep coming while the track and cars are made, so a VR headset does not
	# freeze for a second. Each await may find a newer load started.
	load_id += 1
	var this_load := load_id
	loading = true
	warming = true
	sim.set_paused(true)
	session_laps = []
	session_runs_seen = 0
	session_started_ms = Time.get_ticks_msec()
	_close_overlays()
	# The bench and the checks change settings for the run and put them back
	# after; a run stopped half way must not leave them saved.
	if not self_testing:
		settings.save()
	session_car = car_id
	session_track = track_id
	sim.replay_start()
	if settings.get_value("driving/lap_telemetry"):
		var stamp := Time.get_datetime_string_from_system().replace(":", "-")
		var lap_dir := ProjectSettings.globalize_path("user://recordings/laps").path_join("%s_%s_%s" % [car_id, track_id, stamp])
		sim.set_lap_telemetry(lap_dir)
	cockpit_view = settings.get_value("driving/seat_view")
	show_ghost = settings.get_value("driving/ghost")
	map_mode = clampi(settings.get_value("driving/map_mode"), 0, 3)
	_load_mark("session")
	world = World.new()
	world.visible = false
	world.pace_us = _load_slice_us()
	if load_log != null:
		world.pace_mark = _load_mark
	add_child(world)
	await world.build(sim)
	if this_load != load_id:
		return
	world.visible = true
	_load_mark("world")
	if not await _load_slice(this_load):
		return
	_drop_retired_scenery()
	_load_mark("backdrop freed")
	if not await _load_slice(this_load):
		return
	var info: Dictionary = sim.car_info()
	# Gamepad steering limited by speed for this car (D-159).
	reader.pad_car = info
	reader.pad_speed_steer = settings.get_value("input/pad_speed_steer")
	car_view = CarView.new()
	add_child(car_view)
	car_view.build(info)
	_load_mark("car")
	if not await _load_slice(this_load):
		return
	ghost_view = CarView.new()
	add_child(ghost_view)
	ghost_view.build(info)
	ghost_view.make_ghost()
	_load_mark("ghost car")
	if not await _load_slice(this_load):
		return
	_add_computer_car(info)
	_load_mark("cars")
	if not await _load_slice(this_load):
		return
	await audio.start_paced(info, sim.track_info())
	if this_load != load_id:
		return
	_load_mark("audio")
	if not await _load_slice(this_load):
		return
	skid_marks = SkidMarks.new()
	add_child(skid_marks)
	skid_marks.setup(info)
	tyre_smoke = TyreSmoke.new()
	add_child(tyre_smoke)
	tyre_smoke.setup(info, settings.get_value("display/smoke"))
	_load_mark("effects")
	if not await _load_slice(this_load):
		return
	hud = Hud.new()
	add_child(hud)
	hud.setup(sim)
	hud.ffb_meter.gain_requested.connect(_apply_suggested_gain)
	hud.ffb_meter.peak_gain_requested.connect(_apply_peak_gain)
	hud.set_map_mode(map_mode)
	if vr:
		vr.carry_hud(hud)
	if device_id != "":
		sim.ffb_open(device_id, DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE))
		sim.ffb_set_direct_steering(direct_steering)
	# Wheel, pedals and shifter read on the physics thread at full rate.
	var direct_map: Dictionary = reader.direct_map()
	if not self_testing and (not direct_map.axes.is_empty() or not direct_map.buttons.is_empty()):
		if not sim.set_direct_inputs(direct_map):
			hud.flash(sim.last_error())
	_check_shifter(auto_clutch)
	_load_mark("hud, inputs")
	loading = false
	_warm_up()


# Render pipelines compiled at load, not on the move (D-130). Godot builds
# a pipeline the first time something is drawn with it; for the new scene
# that cost about 260 ms in one frame, a visible freeze just after the car
# appears. The session is held while the first frames draw, until a frame
# compiles nothing new (or WARM_UP_FRAMES), then let go unless the driver
# paused meanwhile.
const WARM_UP_FRAMES := 30
# A session loads in slices of about this much main-thread time a frame
# (D-195): at 90 Hz a frame is 11.1 ms, and drawing takes some of it.
# In a headset only; on a screen a slice is LOAD_SLICE_FLAT_US, as a 25 ms
# frame there passes unseen and 4 ms slices made a load on a slow renderer
# three times as long (CI's startup gate). --vr-slices uses the headset's
# slices on a screen, to measure them.
const LOAD_SLICE_US := 4000
const LOAD_SLICE_FLAT_US := 25000


func _load_slice_us() -> int:
	if DisplayServer.get_name() == "headless":
		return 0
	if vr or "--vr-slices" in OS.get_cmdline_user_args():
		return LOAD_SLICE_US
	return LOAD_SLICE_FLAT_US
var loading := false
var load_id := 0


# Gives the frame back; false if another load (or the end of the session)
# came meanwhile.
func _load_slice(this_load: int) -> bool:
	# Every step its own frame in a headset; on a screen, only once the
	# slice is used up.
	var budget := _load_slice_us()
	if budget == LOAD_SLICE_US or (budget > 0 and Time.get_ticks_usec() - _slice_since > budget):
		await get_tree().process_frame
		_slice_since = Time.get_ticks_usec()
	return this_load == load_id


var _slice_since := 0


# Frame gaps while a session loads (D-195), kept only by --startup-bench.
const FrameLog := preload("res://scripts/frame_log.gd")
var load_log = null


func _load_mark(label: String) -> void:
	if load_log != null:
		load_log.mark(label)


var warming := false
var warm_up_report := ""


func _warm_up() -> void:
	warming = true
	sim.set_paused(true)
	var began := Time.get_ticks_usec()
	var first := _pipeline_compiles()
	var last := first
	var frames := 0
	for i in WARM_UP_FRAMES:
		await get_tree().process_frame
		frames += 1
		_load_mark("warm-up frame %d" % frames)
		var now := _pipeline_compiles()
		if i >= 2 and now == last:
			break
		last = now
	warming = false
	if sim.is_running() and not paused:
		sim.set_paused(false)
	warm_up_report = "%d pipelines compiled over %d frames, %.0f ms, before the session ran" % [
		last - first, frames, (Time.get_ticks_usec() - began) / 1000.0]
	print("warm-up: ", warm_up_report)


# An H-pattern shifter that cannot work as set up says so at the start,
# instead of silently grinding or doing nothing (D-110).
func _check_shifter(auto_clutch: bool) -> void:
	var any_gate := false
	for gate in reader.GEAR_GATES:
		any_gate = any_gate or reader.has_direct(gate) or reader.buttons[gate].device >= 0
	if reader.shift_mode != "h_pattern":
		if any_gate:
			hud.flash("Shifter gates are assigned but Gear change is Sequential, so the lever is ignored (Controls).", 8.0)
		return
	var has_clutch: bool = reader.has_direct("clutch") or reader.axes["clutch"].device >= 0
	if not any_gate:
		hud.flash("H-pattern is selected but no shifter gate is assigned (Controls).", 8.0)
	elif not auto_clutch and not has_clutch:
		hud.flash("No clutch pedal assigned and Automatic clutch is off: gears will not go in.", 8.0)


# Where main's own frame work went, µs, for the bench's spike log (D-184):
# filled only while `proc_timing` is on.
var proc_timing := false
var proc_us := {}


func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_process_session(delta)
	if proc_timing:
		proc_us["total"] = Time.get_ticks_usec() - t0


func _process_session(delta: float) -> void:
	if loading:
		return
	_update_test_drive()
	if scenery and not sim.is_running():
		_fly_scenery(delta)
	if sim == null or not sim.is_running():
		return
	_track_pressures()
	var input: Dictionary = fixed_input if not fixed_input.is_empty() else reader.read(delta)
	sim.set_input(input.steer, input.throttle, input.brake, input.clutch, input.handbrake, input.buttons, input.get("gear", -128))
	# D-173: a mapped device reporting 0 on every axis (asleep, or pedals
	# unplugged) has its pedals read as released; say so now and then.
	silent_check -= delta
	if silent_check <= 0.0:
		silent_check = 1.0
		if reader.get("silent") or sim.status().get("input_silent", false):
			hud.flash("A wheel or pedal set reports no movement on any axis: its pedals are read as released. Check it is switched on and the pedals are plugged in.", 1.5)
	var t_sim := Time.get_ticks_usec()
	var car_xform: Transform3D = sim.car_transform()
	var values: Dictionary = sim.hud()
	_note_laps(values)
	_check_championship()
	_check_battle()
	if not sim.is_running():
		return
	_update_wheel_link()
	var t_views := Time.get_ticks_usec()
	car_view.update(car_xform, sim.wheel_states(), values.get("steering_wheel_angle", 0.0))
	world.update_cones(sim.cones_down())
	skid_marks.update(car_xform, sim.wheel_states(), values)
	tyre_smoke.update(car_xform, sim.wheel_states(), values)
	var ghost: Dictionary = sim.ghost()
	values["ghost_time"] = ghost.get("time", 0.0)
	values["ghost_setup"] = ghost.get("setup", "")
	values["ghost_score"] = ghost.get("score", -1.0)
	values["ghost_has_delta"] = ghost.get("has_delta", false)
	values["ghost_delta"] = ghost.get("delta", 0.0)
	_update_ghost(ghost, car_xform)
	if opponent_view:
		var opp: Dictionary = sim.opponent()
		opponent_view.visible = opp.get("visible", false)
		if opponent_view.visible:
			opponent_view.update(opp.transform, opp.wheels)
	var t_hud := Time.get_ticks_usec()
	hud.update_map(car_xform, ghost_view.visible, ghost_view.global_transform)
	hud.update(values, sim.status(), input, telemetry_on, replay_on)
	var t_audio := Time.get_ticks_usec()
	audio.update(values, input, delta, paused)
	_update_camera(car_xform, delta)
	if proc_timing:
		var t_end := Time.get_ticks_usec()
		proc_us["core"] = t_views - t_sim
		proc_us["views"] = t_hud - t_views
		proc_us["hud"] = t_audio - t_hud
		proc_us["audio"] = t_end - t_audio


# The computer car (D-122): the same model as yours, driven through the
# same inputs by the core's AI driver. Drift mode where the track has judged
# zones, grip laps elsewhere.
func _add_computer_car(info: Dictionary) -> void:
	var choice: int = settings.get_value("menu/computer_car")
	if champ_index >= 0:
		choice = 1 if champ_kind == "race" else 3
	battle_mode = choice == 3
	battle_run_done = false
	battle_next_ms = 0
	if choice == 0 or (self_testing and champ_index < 0 and not battle_check):
		return
	# D-137: 10 m, inside the tandem judge's 15 m "lost the lead" gap. In a
	# battle's run 2 the computer starts 10 m behind and chases (D-142).
	var ahead := 10.0 if choice >= 2 else 0.0
	if battle_mode and sim.battle().run == 2:
		ahead = -10.0
	if champ_index >= 0 and champ_kind == "race":
		# D-139: grip laps beside you, racing over the event's laps.
		var laps: int = sim.championship().events[champ_index].laps
		sim.set_opponent_mistakes(champ_mistakes)
		if not sim.set_race_opponent(session_car, champ_pace, laps):
			push_warning("championship race: " + sim.last_error())
			return
	elif not sim.set_opponent(session_car, "drift", 0.85, ahead):
		if not sim.set_opponent(session_car, "grip", 0.85, ahead):
			push_warning("computer car: " + sim.last_error())
			return
	opponent_view = CarView.new()
	add_child(opponent_view)
	opponent_view.build(info)
	opponent_view.visible = false


func _update_ghost(ghost: Dictionary, car_xform: Transform3D) -> void:
	var shown: bool = show_ghost and ghost.get("visible", false)
	if shown:
		var xform: Transform3D = ghost.transform
		if cockpit_view and xform.origin.distance_to(car_xform.origin) < GHOST_HIDE_DISTANCE:
			shown = false
		else:
			ghost_view.update(xform, ghost.wheels)
	ghost_view.visible = shown


func _update_camera(car_xform: Transform3D, delta: float) -> void:
	if vr:
		# VR is the cockpit view only (D-176).
		var at: Vector3 = car_view.seat_offset + Vector3.UP * settings.get_value("driving/seat_height")
		vr.follow(car_xform * Transform3D(Basis.IDENTITY, at))
		car_view.set_seat_view(true)
		return
	if cockpit_view:
		var seat: Vector3 = car_view.seat_offset + Vector3.UP * settings.get_value("driving/seat_height")
		camera.global_transform = car_xform * Transform3D(Basis.IDENTITY, seat)
		car_view.set_seat_view(true)
		return
	car_view.set_seat_view(false)
	# Chase camera: behind and above, easing toward its target.
	var back := car_xform.basis.z
	back.y = 0.0
	back = back.normalized() if back.length() > 0.01 else Vector3.BACK
	var target := car_xform.origin + back * 7.5 + Vector3.UP * 2.8
	var blend: float = 1.0 - exp(-6.0 * delta)
	camera.global_position = camera.global_position.lerp(target, blend)
	camera.look_at(car_xform.origin + Vector3.UP * 0.6, Vector3.UP)


func _unhandled_key_input(event: InputEvent) -> void:
	if not event.pressed or event.echo or sim == null or not sim.is_running() or photo_mode or loading:
		return
	match event.physical_keycode:
		KEY_ESCAPE:
			_open_pause_menu()
		KEY_C:
			cockpit_view = not cockpit_view
		KEY_G:
			show_ghost = not show_ghost
		KEY_M:
			audio.toggle_mute()
		KEY_N:
			map_mode = (map_mode + 1) % 4
			hud.set_map_mode(map_mode)
			settings.set_value("driving/map_mode", map_mode)
			settings.save()
		KEY_P:
			paused = not paused
			sim.set_paused(paused)
		KEY_F1:
			hud.toggle_debug()
		KEY_F2:
			telemetry_on = not telemetry_on
			if telemetry_on:
				sim.telemetry_start(_recording_path("telemetry", "csv"), 100.0)
			else:
				sim.telemetry_stop()
		KEY_F3:
			# The session is always being recorded; F3 keeps a copy of it so far.
			sim.replay_save(_recording_path("replay", "rpl"))
			hud.flash("replay saved")
		KEY_H:
			hud.visible = not hud.visible
		KEY_F4:
			hud.toggle_ffb_meter()
		KEY_F10:
			_toggle_sound_panel()
		KEY_F12:
			if vr:
				vr.recentre()
		KEY_F11:
			_toggle_tyre_page()
		KEY_F6:
			if Input.is_key_pressed(KEY_SHIFT):
				_save_perf_report()
			else:
				hud.toggle_perf_overlay()
		KEY_F7:
			hud.toggle_coach()
		KEY_F9:
			hud.toggle_drift_panel()
		KEY_F8:
			_open_photo_mode()
		KEY_F5:
			var state: String = sim.status().get("ffb_log_state", "off")
			if state == "waiting" or state == "recording":
				sim.ffb_log_stop()
			else:
				sim.ffb_log_start(_recording_path("ffb_" + session_car + "_" + session_track, "csv"))
				hud.flash("FFB log armed: it records the next full lap")
		KEY_B:
			_practice_point(false)
		KEY_BACKSPACE:
			_practice_point(true)
		KEY_K:
			_apply_suggested_gain()
		KEY_J:
			_apply_peak_gain()
		KEY_BRACKETLEFT:
			_nudge_ffb("gain", -0.01, 0.0, 1.5)
		KEY_BRACKETRIGHT:
			_nudge_ffb("gain", 0.01, 0.0, 1.5)
		KEY_SEMICOLON:
			_nudge_ffb("min_force", -0.01, 0.0, 0.3)
		KEY_APOSTROPHE:
			_nudge_ffb("min_force", 0.01, 0.0, 0.3)


# Practice save points (D-202): B keeps the car's whole state, tyre heat
# and wear included; Backspace puts it back. Once restored, the session's
# laps are practice: no record or ghost is kept. Not in a championship,
# battle or drill, where the core refuses it anyway.
func _practice_point(restore: bool) -> void:
	if champ_index >= 0 or school_panel or ab_panel:
		hud.flash("Save points are for practice sessions")
		return
	if not restore:
		sim.save_point()
		hud.flash("Save point kept: Backspace puts the car back here")
		return
	if not sim.status().get("has_save_point", false):
		hud.flash("No save point yet: press B to keep one")
		return
	var before: int = sim.status().get("restores", 0)
	sim.restore_point()
	await get_tree().create_timer(0.05).timeout
	if sim.is_running() and sim.status().get("restores", 0) > before:
		hud.practice = true
		hud.flash("Back at the save point: laps from here are practice, not records")
	elif sim.is_running():
		hud.flash(sim.status().get("error", "Could not restore"))


# Live force-feedback adjustment while the tuning meter is showing. The
# change is remembered for the preset, as on the Controls screen.
func _nudge_ffb(name: String, step: float, lowest: float, highest: float) -> void:
	if not hud.ffb_meter_visible():
		return
	var config: Dictionary = sim.ffb_config()
	var value: float = clamp(snappedf(config.get(name, 0.0) + step, 0.001), lowest, highest)
	if sim.ffb_set(name, value):
		settings.set_ffb(config.get("id", ""), name, value)
		settings.save()
		hud.flash("%s %.2f" % [name.replace("_", " "), value])


# The gain the core suggests for clipping under 2 % of this lap (D-123).
func _apply_suggested_gain() -> void:
	if not hud.ffb_meter_visible():
		return
	var g: float = sim.status().get("suggested_gain", -1.0)
	if g <= 0.0:
		hud.flash("No gain suggestion yet: drive 5 s of a timed lap")
		return
	var config: Dictionary = sim.ffb_config()
	if sim.ffb_set("gain", snappedf(g, 0.01)):
		settings.set_ffb(config.get("id", ""), "gain", snappedf(g, 0.01))
		settings.save()
		hud.flash("gain %.2f, for clipping under 2%% of a lap like this one" % g)


# Drift school (D-169): the drift car on the test track's skidpad, with a
# manual clutch for the clutch kick, and the drill panel.
var school_panel = null


func _start_drift_school(car_id: String, ffb_preset: String, device_id: String, direct_steering: bool) -> void:
	sim.battle_reset()
	await _start_driving(car_id, "test_track", false, true, ffb_preset, device_id, direct_steering)
	if not sim.is_running():
		return
	school_panel = DriftSchool.new()
	school_panel.setup(sim)
	add_child(school_panel)


# The blind force-feedback A/B test (D-201): a fixed route per preset, the
# grip preset on the autocross with the Tern GT, the drift preset on the
# skidpad with the Kestrel RC. The panel restarts the session between runs.
var ab_panel = null


func _start_ffb_ab(ffb_preset: String, device_id: String, direct_steering: bool) -> void:
	var drift := ffb_preset.contains("drift")
	sim.battle_reset()
	if drift:
		await _start_driving("coupe_kestrel_rc", "test_track", false, true, ffb_preset, device_id, direct_steering)
	else:
		await _start_driving("hatch_tern_gt", "autocross_lot", true, true, ffb_preset, device_id, direct_steering)
	if not sim.is_running():
		return
	ab_panel = FfbAb.new()
	ab_panel.setup(sim, settings, ffb_preset, "drift" if drift else "grip")
	ab_panel.restart_requested.connect(_ab_restart)
	add_child(ab_panel)


# --ffb-ab-check (D-201): the computer drives the whole drift-preset test
# with 3 s runs and no wheel opened, picking setting 1 each time; checks the
# log has a row per trial and the preset comes back as it was.
func _ffb_ab_check() -> void:
	self_testing = true
	var preset := "fanatec_csl_elite_drift"
	sim.ffb_load_preset(preset)
	var before: Dictionary = sim.ffb_config()
	await _start_ffb_ab(preset, "", false)
	if ab_panel == null:
		printerr("ffb ab check: FAIL, the test did not start: " + sim.last_error())
		get_tree().quit(1)
		return
	var ab_mode := "grip"  # the drift law needs a drift line the skidpad lacks
	ab_panel.run_s = 3.0
	ab_panel.auto_pick = true
	ab_panel.run_ready.connect(func() -> void: sim.set_ai_driver(ab_mode, 0.6))
	ab_panel.session_ready()
	var got: Array = []
	ab_panel.finished.connect(func(p: String) -> void: got.append(p))
	var waited := 0.0
	while got.is_empty() and waited < 240.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	var fails := PackedStringArray()
	var path: String = got[0] if not got.is_empty() else ""
	if path == "":
		fails.append("did not finish in 240 s (state %s, trial %d)" % [ab_panel.state if ab_panel else "gone", ab_panel.trial if ab_panel else -1])
	else:
		var data: Array = []
		for r in FileAccess.get_file_as_string(path).split("\n", false):
			if not r.begins_with("#") and not r.begins_with("trial"):
				data.append(r)
		if data.size() != FfbAb.VARIANTS.size():
			fails.append("%d rows, expected %d" % [data.size(), FfbAb.VARIANTS.size()])
		for r in data:
			var c: PackedStringArray = r.split(",")
			if c.size() != 11 or not (c[6] in ["variant", "base"]):
				fails.append("bad row: " + r)
		print("ffb ab check: log ", path)
		print(FileAccess.get_file_as_string(path))
	var after: Dictionary = sim.ffb_config()
	for v in FfbAb.VARIANTS:
		if absf(float(after.get(v[0], 0.0)) - float(before.get(v[0], 0.0))) > 1e-6:
			fails.append("%s not restored: %s, was %s" % [v[0], after.get(v[0]), before.get(v[0])])
	for f in fails:
		printerr("ffb ab check: FAIL ", f)
	if fails.is_empty():
		print("ffb ab check: PASS")
	get_tree().quit(0 if fails.is_empty() else 1)


# --wheel-pick-check (D-206): what picking a wheel costs, without opening a
# real one. While the computer drives, the menu's device list is read and
# the `probe` device is opened: the listing work of opening a DirectInput
# wheel, then a null device. Reports the longest stretch the simulation's
# tick stood still and the F6 report's worst frame over the 4 s.
func _wheel_pick_check() -> void:
	self_testing = true
	await _start_driving("hatch_tern_gt", "test_track", true, true, sim.list_ids("ffb")[0], "", false)
	while warming:
		await get_tree().process_frame
	sim.set_ai_driver("grip", 0.6)
	await get_tree().create_timer(2.0).timeout
	hud.perf_overlay.visible = true
	await get_tree().create_timer(1.0).timeout
	var t_end := Time.get_ticks_usec() + 4_000_000
	var last_tick: int = sim.hud().tick
	var last_change := Time.get_ticks_usec()
	var longest := 0.0
	var frame_worst := 0.0
	var last_frame := Time.get_ticks_usec()
	var listed := -1
	var opened := false
	while Time.get_ticks_usec() < t_end:
		if listed < 0 and Time.get_ticks_usec() > t_end - 3_500_000:
			listed = sim.ffb_devices().size()
		if not opened and Time.get_ticks_usec() > t_end - 2_500_000:
			opened = true
			sim.ffb_open("probe", DisplayServer.window_get_native_handle(DisplayServer.WINDOW_HANDLE))
		await get_tree().process_frame
		var now := Time.get_ticks_usec()
		frame_worst = maxf(frame_worst, (now - last_frame) / 1000.0)
		last_frame = now
		var tick: int = sim.hud().tick
		if tick != last_tick:
			last_tick = tick
			last_change = now
		longest = maxf(longest, (now - last_change) / 1000.0)
	var path: String = hud.perf_overlay.save_report(settings.values, {"check": "wheel pick"})
	var worst := ""
	for line in FileAccess.get_file_as_string(path).split("\n"):
		if line.begins_with("worst_ms"):
			worst = line
	print("wheel pick check: sim tick stood still for up to %.0f ms; worst frame over the 4 s %.1f ms; F6 report (last 60 s, loading included) %s (%s); %d devices listed; link %s" % [longest, frame_worst, worst, path, listed, sim.status().get("wheel", "?")])
	get_tree().quit(0)


# --practice-check (D-202): B and Backspace through the key handler, with
# the computer driving and no wheel opened: the car goes back, the HUD says
# practice.
func _practice_check() -> void:
	self_testing = true
	await _start_driving("hatch_tern_gt", "ridgeline_circuit", true, true, sim.list_ids("ffb")[0], "", false)
	while warming:
		await get_tree().process_frame
	sim.set_ai_driver("grip", 0.8)
	await get_tree().create_timer(3.0).timeout
	var key := InputEventKey.new()
	key.pressed = true
	key.physical_keycode = KEY_B
	_unhandled_key_input(key)
	await get_tree().create_timer(0.1).timeout
	var at_point: Dictionary = sim.hud()
	await get_tree().create_timer(3.0).timeout
	var later: Dictionary = sim.hud()
	key.physical_keycode = KEY_BACKSPACE
	_unhandled_key_input(key)
	await get_tree().create_timer(0.3).timeout
	var back: Dictionary = sim.hud()
	var st: Dictionary = sim.status()
	var fails := PackedStringArray()
	if st.get("restores", 0) != 1:
		fails.append("restores %s, error %s" % [st.get("restores"), st.get("error")])
	if not hud.practice:
		fails.append("the HUD does not say practice")
	# The computer drove on for 0.2 s after the restore; well short of the
	# 3 s that took the car on.
	print("practice check: speed at point %.1f, later %.1f, back %.1f m/s; ticks %d %d %d" % [at_point.speed, later.speed, back.speed, at_point.tick, later.tick, back.tick])
	if back.tick < later.tick:
		fails.append("the clock went back")
	for f in fails:
		printerr("practice check: FAIL ", f)
	if fails.is_empty():
		print("practice check: PASS")
	get_tree().quit(0 if fails.is_empty() else 1)


func _ab_restart() -> void:
	await _start_driving.callv(last_drive.duplicate())
	if ab_panel and sim.is_running():
		ab_panel.session_ready()


# Guided input delay test (D-207).
var delay_panel = null


func _start_input_delay_test(ffb_preset: String, device_id: String, device_name: String) -> void:
	sim.battle_reset()
	await _start_driving("hatch_tern_gt", "test_track", true, true, ffb_preset, device_id, false)
	if not sim.is_running():
		return
	# Steering from the force-feedback device's own read would stand in for
	# the per-frame path in part 1.
	sim.ffb_set_direct_steering(false)
	delay_panel = InputDelayTest.new()
	delay_panel.setup(sim, reader, ffb_preset, device_name if device_id != "" else "none")
	add_child(delay_panel)


func _end_input_delay_test() -> void:
	if delay_panel:
		delay_panel.queue_free()
		delay_panel = null


# --input-delay-check (D-207): the whole test with 4 s parts, the computer
# driving, no wheel opened and a stand-in device read on the physics thread.
# Checks the file has both parts and the physics-thread read was timed.
func _input_delay_check() -> void:
	self_testing = true
	await _start_input_delay_test(sim.list_ids("ffb")[0], "", "")
	if delay_panel == null:
		printerr("input delay check: FAIL, the test did not start: " + sim.last_error())
		get_tree().quit(1)
		return
	delay_panel.intro_s = 0.5
	delay_panel.left = 0.5
	delay_panel.phase_s = 4.0
	delay_panel.null_device = true
	sim.set_ai_driver("grip", 0.6)
	var got: Array = []
	delay_panel.finished.connect(func(p: String) -> void: got.append(p))
	var waited := 0.0
	while got.is_empty() and waited < 60.0:
		await get_tree().process_frame
		waited += get_process_delta_time()
	var fails := PackedStringArray()
	var path: String = got[0] if not got.is_empty() else ""
	if path == "":
		fails.append("no file written")
	else:
		var text := FileAccess.get_file_as_string(path)
		for key in ["[setup]", "[summary]", "[samples]", "frame_handover_ms", "direct_read_ms", "frame_path_total_ms"]:
			if not text.contains(key):
				fails.append("missing " + key)
		var sm: Dictionary = delay_panel.summary()
		if sm.direct_read_ms <= 0.0:
			fails.append("physics-thread read not timed (%.3f)" % sm.direct_read_ms)
		if _count_part(text, "frame") < 1 or _count_part(text, "direct") < 1:
			fails.append("samples missing a part")
		if delay_panel.direct_note != "":
			fails.append("direct note: " + delay_panel.direct_note)
	if not sim.status().get("direct_inputs", true) == false:
		fails.append("direct inputs left on after the test")
	if fails.is_empty():
		print("input delay check: PASS (%s)" % path)
		get_tree().quit(0)
	else:
		printerr("input delay check: FAIL, " + "; ".join(fails))
		get_tree().quit(1)


func _count_part(text: String, part: String) -> int:
	var n := 0
	for line in text.split("\n"):
		if line.begins_with(part + ","):
			n += 1
	return n


func _end_ffb_ab() -> void:
	if ab_panel:
		ab_panel.restore()
		ab_panel.queue_free()
		ab_panel = null


# Time-trial records (D-167).
var records_screen = null


func _show_records() -> void:
	_close_overlays()
	records_screen = Records.new()
	records_screen.setup(sim)
	records_screen.back_requested.connect(func() -> void:
		records_screen.queue_free()
		records_screen = null
		_show_menu())
	_show_overlay(records_screen)


# The tyre page (D-165), read only.
var tyre_page = null


func _toggle_tyre_page() -> void:
	if tyre_page:
		tyre_page.queue_free()
		tyre_page = null
		return
	if not sim.is_running():
		return
	tyre_page = TyrePage.new()
	tyre_page.setup(sim)
	add_child(tyre_page)


# Engine sound tuning (D-161), for the car being driven.
var sound_panel = null


func _toggle_sound_panel() -> void:
	if sound_panel:
		sound_panel.queue_free()
		sound_panel = null
		return
	if not sim.is_running():
		return
	sound_panel = SoundPanel.new()
	sound_panel.setup(audio, _find_data_dir().path_join("cars").path_join(session_car + ".toml"), sim.car_info())
	sound_panel.closed.connect(_toggle_sound_panel)
	add_child(sound_panel)


# The gain that puts this lap's peak at 90 % of the wheel's torque (D-158),
# remembered for the preset in use (the CSL Elite's, on that wheel).
func _apply_peak_gain() -> void:
	if not hud.ffb_meter_visible():
		return
	var g: float = sim.status().get("suggested_gain_peak", -1.0)
	if g <= 0.0:
		hud.flash("No peak gain yet: drive 5 s of a timed lap")
		return
	var config: Dictionary = sim.ffb_config()
	if sim.ffb_set("gain", snappedf(g, 0.01)):
		settings.set_ffb(config.get("id", ""), "gain", snappedf(g, 0.01))
		settings.save()
		hud.flash("gain %.2f: this lap's peak at 90%% of the wheel's torque" % g)


# Photo mode: the session is paused while it is open and resumes after,
# unless it was paused already.
# Shift+F6 (D-198): the last 60 s of frame times, spikes, settings and
# hardware, to the save folder's perf/.
func _save_perf_report() -> void:
	var extra := {
		"car": sim.car_info().get("name", ""),
		"track": sim.track_info().get("name", ""),
		"vr": vr != null,
		"demo": OS.has_feature("demo"),
	}
	var path: String = hud.perf_overlay.save_report(settings.values, extra)
	hud.flash(("Performance report saved: " + path) if path != "" else "Performance report not saved", 4.0)
	if path != "":
		print("perf report: ", path)


func _open_photo_mode() -> void:
	if photo_mode:
		return
	var was_paused := paused
	sim.set_paused(true)
	var hud_was_visible: bool = hud.visible
	hud.visible = false
	photo_mode = PhotoMode.new()
	photo_mode.setup(camera)
	photo_mode.closed.connect(func() -> void:
		photo_mode = null
		hud.visible = hud_was_visible
		if not was_paused:
			sim.set_paused(false))
	add_child(photo_mode)


# A lost wheel (D-140). The core stops the force, pauses and reconnects the
# devices it reads; a wheel read through Godot's joypads is followed here.
# Either way the pause menu is open while it is gone, and the banner says
# what is happening.
func _update_wheel_link() -> void:
	var state: String = sim.status().get("wheel", "none")
	var watched := "ok"
	# Only while the player drives through the reader: not a bench, a
	# tool's fixed input or the computer driving. D-186: benches and checks
	# (self_testing) were not excluded, so an attached wheel that went quiet
	# paused a render bench for good.
	if fixed_input.is_empty() and not self_testing and reader and reader.has_method("device_report"):
		watched = device_watch.update(reader, sim.status().get("input_silent", false))
	if watched == "lost":
		state = "lost"
	elif watched == "back" and state != "lost":
		state = "reconnected"
	if state == "lost" and not pause_menu and not photo_mode:
		_open_pause_menu()
	if state == "lost":
		# Paused here as well as by the menu: nothing runs until it is back.
		sim.set_paused(true)
	if state != "lost" and state != "reconnected":
		if wheel_banner:
			wheel_banner.visible = false
		return
	if not wheel_banner:
		wheel_banner = CanvasLayer.new()
		wheel_banner.layer = 20
		var panel := PanelContainer.new()
		panel.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 24)
		panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
		wheel_label = Label.new()
		wheel_label.add_theme_font_size_override("font_size", 22)
		wheel_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		panel.add_child(wheel_label)
		wheel_banner.add_child(panel)
		_show_overlay(wheel_banner)
	wheel_banner.visible = true
	var name: String = sim.status().get("wheel_name", "")
	if watched != "ok":
		name = ", ".join(device_watch.names)
	if name == "":
		name = "the wheel"
	if state == "lost" and watched == "lost" and device_watch.reason == "no data":
		wheel_label.text = "No data from: %s\nEvery axis reads 0 (switched off, asleep, or its pedals unplugged). The session is paused and its pedals read as released." % name
		wheel_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.45))
	elif state == "lost":
		wheel_label.text = "Disconnected: %s\nThe session is paused and its pedals read as released. Plug it back in; it is found again by itself." % name
		wheel_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.45))
	else:
		wheel_label.text = "Reconnected: %s\nIts bindings, calibration and force-feedback preset are restored. Press any wheel or pad button, or Resume, to drive on." % name
		wheel_label.add_theme_color_override("font_color", Color(0.6, 1.0, 0.6))


# A device came back (D-182, D-140): any button on a wheel or pad resumes,
# so a driver need not reach for the keyboard.
func _input(event: InputEvent) -> void:
	if not (event is InputEventJoypadButton and event.pressed) or pause_menu == null or sim == null:
		return
	if device_watch.state == "back" or sim.status().get("wheel", "") == "reconnected":
		get_viewport().set_input_as_handled()
		pause_menu.resume_requested.emit()


func _open_pause_menu() -> void:
	if pause_menu:
		return
	sim.set_paused(true)
	pause_menu = PauseMenu.new()
	pause_menu.resume_requested.connect(func() -> void:
		pause_menu.queue_free()
		pause_menu = null
		# While a wheel is lost the core keeps the session paused, and the
		# menu opens again next frame; so does a lost bound device (D-182).
		if device_watch.resume():
			sim.set_paused(paused))
	pause_menu.restart_requested.connect(_restart_session)
	pause_menu.end_requested.connect(_end_session)
	pause_menu.quit_requested.connect(_show_menu)
	pause_menu.ffb_requested.connect(func() -> void:
		var page = FfbPage.new()
		page.setup(sim, settings)
		_open_pause_page(page, page.closed, 0))
	pause_menu.inputs_requested.connect(func() -> void:
		var page = LiveInputs.new()
		page.setup(reader)
		_open_pause_page(page, page.closed, 0))
	pause_menu.setup_requested.connect(func() -> void:
		var page = Garage.new()
		page.setup(sim, settings, last_drive[0], last_drive[1])
		# Its Done hands the setup to the core for the next session.
		_open_pause_page(page, page.closed, 1))
	_show_overlay(pause_menu)


func _vr_fallback_notice() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 30
	var label := Label.new()
	label.text = "VR: no headset found (OpenXR did not start). Running on the screen."
	label.add_theme_font_size_override("font_size", 20)
	label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.4))
	label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM, Control.PRESET_MODE_MINSIZE, 40)
	label.grow_horizontal = Control.GROW_DIRECTION_BOTH
	layer.add_child(label)
	add_child(layer)
	get_tree().create_timer(10.0).timeout.connect(layer.queue_free)


# A page of the pause menu (D-183), shown over it until its own close
# signal (with `args` arguments) or the cancel button.
func _open_pause_page(page: CanvasLayer, closed: Signal, args: int) -> void:
	var close := func() -> void:
		settings.save()
		reader.save_config()
		if is_instance_valid(page):
			page.queue_free()
		if pause_menu:
			pause_menu.page_closed()
	closed.connect(close.unbind(args) if args > 0 else close)
	_show_overlay(page)
	if pause_menu:
		pause_menu.open_page(page, close)


# Adds a menu or screen; in VR it is carried to the panel in the cockpit
# (D-183), as the headset shows nothing drawn over the main view.
func _show_overlay(node: Node) -> void:
	add_child(node)
	if vr and node is CanvasLayer:
		vr.carry_overlay(node)


# The bound Pause button (D-183): opens the pause menu while driving, and
# resumes from it when no page is open.
func _on_pause_button() -> void:
	if sim == null or not sim.is_running() or photo_mode:
		return
	if pause_menu == null:
		_open_pause_menu()
	elif pause_menu.page == null:
		pause_menu.resume_requested.emit()


# A fresh session with the same car, track and settings.
func _restart_session() -> void:
	var again := last_drive.duplicate()
	_clear_session()
	_close_overlays()
	_start_driving.callv(again)


# Remembers the hottest tire pressures of the session.
func _track_pressures() -> void:
	var hud: Dictionary = sim.hud()
	if not hud.has("pressure"):
		return
	for i in 4:
		hot_pressure_peak[i] = maxf(hot_pressure_peak[i], hud.pressure[i])
		cold_pressure_set[i] = hud.get("pressure_cold", hud.pressure)[i]


# Leaves the session and shows what happened in it.
func _end_session() -> void:
	_end_ffb_ab()
	_end_input_delay_test()
	if last_drive.size() > 1 and hot_pressure_peak[0] > 0.0:
		settings.set_value("garage/pressures/" + last_drive[0], {
			"track": sim.track_info().get("name", ""),
			"cold": cold_pressure_set.duplicate(), "hot": hot_pressure_peak.duplicate()})
		settings.save()
	hot_pressure_peak = [0.0, 0.0, 0.0, 0.0]
	var car_name: String = sim.car_info().get("name", "")
	var track_name: String = sim.track_info().get("name", "")
	var ghost_time: float = sim.ghost().get("time", 0.0)
	var ghost_setup: String = sim.ghost().get("setup", "")
	var setup_name: String = sim.session_setup_name()
	_note_laps(sim.hud())
	var duration := (Time.get_ticks_msec() - session_started_ms) / 1000.0
	var invalid: int = sim.hud().get("invalid_runs", 0)
	var laps := session_laps.duplicate()
	_clear_session()
	_close_overlays()
	_show_scenery()
	results = Results.new()
	results.setup({
		"car": car_name, "track": track_name, "duration": duration, "laps": laps,
		"invalid": invalid, "ghost_time": ghost_time, "replay": session_replay,
		"setup": setup_name, "ghost_setup": ghost_setup,
	})
	results.replay_requested.connect(func(path: String) -> void:
		_show_replays()
		_watch_replay(path))
	results.again_requested.connect(func() -> void:
		_close_overlays()
		_start_driving.callv(last_drive.duplicate()))
	results.title_requested.connect(_show_menu)
	_show_overlay(results)


# Records each lap or run the core counted, as it is counted.
func _note_laps(values: Dictionary) -> void:
	var runs: int = values.get("runs", 0)
	if runs > session_runs_seen:
		session_laps.append({"time": values.get("last_time", 0.0), "cones": values.get("last_cones_hit", 0)})
		session_runs_seen = runs


# Appends the input delay the core measured to a log, one line per
# session, so the per-frame and physics-thread paths can be compared.
func _log_input_delay() -> void:
	var s: Dictionary = sim.status()
	if not s.has("input_delay_frame_ms"):
		return
	var dir := ProjectSettings.globalize_path("user://recordings")
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir.path_join("input_delay.log")
	var file := FileAccess.open(path, FileAccess.READ_WRITE if FileAccess.file_exists(path) else FileAccess.WRITE)
	if file == null:
		return
	file.seek_end()
	file.store_line("%s  %s on %s  fps %.0f  direct %s  frame path %.2f ms (max %.2f)  device read %.3f ms (max %.3f)  steering lag %s" % [
		Time.get_datetime_string_from_system(), session_car, session_track, Engine.get_frames_per_second(),
		"on" if s.get("direct_inputs", false) else "off",
		s.get("input_delay_frame_ms", 0.0), s.get("input_delay_frame_max_ms", 0.0),
		s.get("input_delay_direct_ms", 0.0), s.get("input_delay_direct_max_ms", 0.0),
		("%.1f ms" % s.get("steer_lag_ms", 0.0)) if s.get("steer_lag_measured", false) else "not measured"])


func _recording_path(kind: String, extension: String) -> String:
	var stamp := Time.get_datetime_string_from_system().replace(":", "-")
	var dir := ProjectSettings.globalize_path("user://recordings")
	DirAccess.make_dir_recursive_absolute(dir)
	return dir.path_join("%s_%s.%s" % [kind, stamp, extension])


func _exit_tree() -> void:
	if sim and sim.is_running():
		sim.stop_session()
