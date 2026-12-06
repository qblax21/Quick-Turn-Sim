# SPDX-License-Identifier: Apache-2.0
# VR for the cockpit view (D-176), behind `--vr`. Godot's own OpenXR, with
# whatever OpenXR runtime the PC has (SteamVR, Meta Horizon, WMR). Drawing
# only: the head sits at the driver's seat and moves with the car; the HUD
# is drawn into a panel fixed above the dashboard. Nothing else changes.
#
# OpenXR has to be switched on when the engine starts, so `--vr` without it
# starts the game again with Godot's `--xr-mode on` (which also turns on the
# XR shaders) and quits. F12 recentres the seat on the head.
#
# Frame timing goes to the console and user://vr_timing.txt every 5 s:
# frame time, the GPU time for both eyes (drawn in one multiview pass) and
# the headset's refresh rate.
extends Node3D

const HUD_SIZE := Vector2i(1280, 720)
# The HUD panel: width, m, and where it sits from the seat (m, car axes:
# x right, y up, -z forward), tilted back toward the driver.
const PANEL_WIDTH := 0.62
const PANEL_AT := Vector3(0.0, -0.10, -0.78)
const PANEL_TILT_DEG := 12.0

var xr: XRInterface
var origin: XROrigin3D
var head: XRCamera3D
var hud_view: SubViewport
var panel: MeshInstance3D
var frames := 0
var over := 0
var frame_sum := 0.0
var gpu_sum := 0.0
var since := 0.0
var log_lines: PackedStringArray = []


static func wanted() -> bool:
	return "--vr" in OS.get_cmdline_user_args()


# If `--vr` was given but OpenXR is not running, starts the game again with
# it on and returns true (the caller quits).
static func relaunch_if_needed() -> bool:
	if not wanted():
		return false
	var iface := XRServer.find_interface("OpenXR")
	if iface != null and iface.is_initialized():
		return false
	if "--vr-relaunched" in OS.get_cmdline_user_args():
		printerr("VR: OpenXR did not start; is a headset connected and its runtime running? Carrying on without VR.")
		return false
	var args := PackedStringArray(["--xr-mode", "on"])
	if OS.has_feature("editor"):
		args.append_array(["--path", ProjectSettings.globalize_path("res://")])
	args.append_array(OS.get_cmdline_args())
	args.append("--")
	args.append_array(OS.get_cmdline_user_args())
	args.append("--vr-relaunched")
	OS.create_process(OS.get_executable_path(), args)
	return true


# Starts VR on the main viewport; false if OpenXR is not running.
func start() -> bool:
	xr = XRServer.find_interface("OpenXR")
	if xr == null or not xr.is_initialized():
		return false
	var vp := get_viewport()
	vp.use_xr = true
	# The headset paces the frames; the desktop's vsync must not.
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	RenderingServer.viewport_set_measure_render_time(vp.get_viewport_rid(), true)
	origin = XROrigin3D.new()
	add_child(origin)
	head = XRCamera3D.new()
	head.far = 3000.0
	origin.add_child(head)
	head.current = true
	return true


# Moves the HUD (a CanvasLayer) into a panel fixed in the car.
func carry_hud(hud: CanvasLayer) -> void:
	# The last session's panel goes with its HUD.
	for old in [hud_view, panel]:
		if old:
			old.queue_free()
	hud_view = SubViewport.new()
	hud_view.size = HUD_SIZE
	hud_view.transparent_bg = true
	hud_view.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(hud_view)
	hud.get_parent().remove_child(hud)
	hud_view.add_child(hud)
	panel = MeshInstance3D.new()
	var quad := QuadMesh.new()
	quad.size = Vector2(PANEL_WIDTH, PANEL_WIDTH * HUD_SIZE.y / HUD_SIZE.x)
	panel.mesh = quad
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_texture = hud_view.get_texture()
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	panel.material_override = m
	panel.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	panel.transform = Transform3D(Basis(Vector3.RIGHT, deg_to_rad(PANEL_TILT_DEG)), PANEL_AT)
	origin.add_child(panel)


# The seat, in the world, each frame: the head is tracked from there.
func follow(seat: Transform3D) -> void:
	origin.global_transform = seat


func recentre() -> void:
	XRServer.center_on_hmd(XRServer.RESET_BUT_KEEP_TILT, true)


func _process(delta: float) -> void:
	if xr == null:
		return
	var hz: float = xr.get("display_refresh_rate") if xr.get("display_refresh_rate") else 90.0
	frames += 1
	frame_sum += delta
	if delta > 1.0 / hz * 1.05:
		over += 1
	gpu_sum += RenderingServer.viewport_get_measured_render_time_gpu(get_viewport().get_viewport_rid())
	since += delta
	if since < 5.0:
		return
	var line := "VR: %.0f Hz headset, frame %.2f ms mean (budget %.2f), %.1f %% of frames over budget, GPU %.2f ms for both eyes (%.2f per eye)" % [
		hz, 1000.0 * frame_sum / frames, 1000.0 / hz, 100.0 * over / frames, gpu_sum / frames, 0.5 * gpu_sum / frames]
	print(line)
	log_lines.append(line)
	var f := FileAccess.open("user://vr_timing.txt", FileAccess.WRITE)
	if f:
		f.store_string("\n".join(log_lines) + "\n")
	frames = 0
	over = 0
	frame_sum = 0.0
	gpu_sum = 0.0
	since = 0.0
