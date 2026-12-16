# SPDX-License-Identifier: Apache-2.0
# Builds placeholder geometry for a track from what the simulation core
# reports: ground, surface regions, cones, gates and painted markers. Colours
# and ground textures generated at start-up (D-180); no art.
extends Node3D

const Scenery := preload("res://scripts/scenery.gd")
const Trackside := preload("res://scripts/trackside.gd")

const SURFACE_COLORS := {
	"tarmac": Color(0.23, 0.24, 0.26),
	"gravel": Color(0.62, 0.55, 0.42),
	"dirt": Color(0.36, 0.42, 0.24),
	"kerb": Color(0.80, 0.22, 0.20),
	"grass": Color(0.27, 0.45, 0.18),
	"painted_line": Color(0.92, 0.92, 0.90),
}
const CONE_COLOR := Color(1.0, 0.45, 0.05)
const CONE_DOWN_COLOR := Color(0.45, 0.2, 0.05)

var cone_nodes: Array = []
var cone_was_down := PackedByteArray()
var sim_ref
var has_terrain := false
# The terrain mesh is drawn this far below the true ground so its coarse
# grid never pokes through the exactly shaped road.
const TERRAIN_DROP := 0.08
# Kerbs are drawn this far above the surface the core gives them, so they
# never sink into the road or terrain beneath.
const KERB_LIFT := 0.006
# Generated textures are shared by every World (static, D-195): a
# NoiseTexture2D makes its first image on the main thread, 20-200 ms each,
# and the drive's world used to make again what the menu backdrop had.
static var grain: NoiseTexture2D
# Barrier pieces (by index into track_walls) the trackside detail drew as
# tyre walls (D-181).
var tyre_pieces := {}
var ground_plane: MeshInstance3D
const GROUND_SHADER := preload("res://shaders/ground.gdshader")
static var ground_textures := {}
static var macro_texture: NoiseTexture2D
# How each surface looks up close (D-180): the noise for its detail texture,
# the texture's light and dark (multiplied by the surface colour; 0 to 1), metres per
# repeat as detail_scale's inverse, and how bumpy and shiny it is. Looks
# chosen by eye; nothing here is measured.
const GROUND_LOOKS := {
	# Fine aggregate in a darker binder; patches from the broad variation.
	"tarmac": {"seed": 3, "noise": FastNoiseLite.TYPE_SIMPLEX_SMOOTH, "frequency": 0.03, "octaves": 6,
		"dark": Color(0.58, 0.58, 0.59), "light": Color(1.0, 0.99, 0.97), "bump": 3.0,
		"detail_scale": 0.5, "macro_strength": 0.35, "normal_strength": 0.35,
		"roughness_base": 0.82, "roughness_spread": 0.1},
	# Stones a few centimetres across.
	"gravel": {"seed": 5, "noise": FastNoiseLite.TYPE_CELLULAR, "frequency": 0.035, "octaves": 2,
		"dark": Color(0.66, 0.63, 0.58), "light": Color(1.0, 0.98, 0.94), "bump": 8.0,
		"detail_scale": 0.5, "macro_strength": 0.3, "normal_strength": 0.9,
		"roughness_base": 0.92, "roughness_spread": 0.06},
	# Tufts and bare patches, in broad light and dark swathes.
	"grass": {"seed": 9, "noise": FastNoiseLite.TYPE_SIMPLEX, "frequency": 0.025, "octaves": 6,
		"dark": Color(0.5, 0.53, 0.42), "light": Color(1.0, 1.0, 0.9), "bump": 5.0,
		"detail_scale": 0.2, "macro_strength": 0.6, "normal_strength": 0.55,
		"roughness_base": 0.95, "roughness_spread": 0.04},
	"dirt": {"seed": 13, "noise": FastNoiseLite.TYPE_SIMPLEX, "frequency": 0.03, "octaves": 5,
		"dark": Color(0.55, 0.5, 0.45), "light": Color(1.0, 0.97, 0.92), "bump": 5.0,
		"detail_scale": 0.35, "macro_strength": 0.4, "normal_strength": 0.6,
		"roughness_base": 0.93, "roughness_spread": 0.05},
	# Paint: nearly flat, a little smoother than the road under it.
	"painted_line": {"seed": 3, "noise": FastNoiseLite.TYPE_SIMPLEX_SMOOTH, "frequency": 0.16, "octaves": 3,
		"dark": Color(0.85, 0.85, 0.85), "light": Color(1.0, 1.0, 1.0), "bump": 2.0,
		"detail_scale": 0.5, "macro_strength": 0.1, "normal_strength": 0.25,
		"roughness_base": 0.7, "roughness_spread": 0.08},
}


func _material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.roughness = 0.95
	return m


# Ground material (D-180): the ground shader with the surface's own detail
# texture, normal map and roughness, all generated here. `surface` picks the
# look (a surface id; grass for land); `vertex_colors` multiplies in the
# mesh's colours, given in sRGB. --plain-ground gives the earlier material,
# one shared grain and no normal map, for measuring what this costs.
func _ground_material(color: Color, surface: String = "tarmac", vertex_colors: bool = false) -> Material:
	if "--plain-ground" in OS.get_cmdline_user_args():
		var plain := _plain_ground_material(color)
		plain.vertex_color_use_as_albedo = vertex_colors
		plain.vertex_color_is_srgb = vertex_colors
		return plain
	var look: Dictionary = GROUND_LOOKS.get(surface, GROUND_LOOKS["tarmac"])
	var textures: Array = _ground_textures(surface if GROUND_LOOKS.has(surface) else "tarmac")
	var m := ShaderMaterial.new()
	m.shader = GROUND_SHADER
	m.set_shader_parameter("base_color", color)
	m.set_shader_parameter("use_vertex_color", vertex_colors)
	m.set_shader_parameter("detail_albedo", textures[0])
	m.set_shader_parameter("detail_normal", textures[1])
	m.set_shader_parameter("macro", _macro_texture())
	for key in ["detail_scale", "macro_strength", "normal_strength", "roughness_base", "roughness_spread"]:
		m.set_shader_parameter(key, look[key])
	return m


# Detail texture and normal map for a surface look, made once and shared:
# seamless noise, 512 pixels, mipmapped.
func _ground_textures(surface: String) -> Array:
	if ground_textures.has(surface):
		return ground_textures[surface]
	var look: Dictionary = GROUND_LOOKS[surface]
	var noise := FastNoiseLite.new()
	noise.seed = look.seed
	noise.noise_type = look.noise
	noise.frequency = look.frequency
	noise.fractal_octaves = look.octaves
	if look.noise == FastNoiseLite.TYPE_CELLULAR:
		noise.cellular_return_type = FastNoiseLite.RETURN_DISTANCE2_SUB
		noise.cellular_jitter = 0.9
	var ramp := Gradient.new()
	ramp.set_color(0, look.dark)
	ramp.set_color(1, look.light)
	var albedo := NoiseTexture2D.new()
	albedo.width = 512
	albedo.height = 512
	albedo.seamless = true
	albedo.generate_mipmaps = true
	albedo.noise = noise
	albedo.color_ramp = ramp
	var normal := NoiseTexture2D.new()
	normal.width = 512
	normal.height = 512
	normal.seamless = true
	normal.generate_mipmaps = true
	normal.noise = noise
	normal.as_normal_map = true
	normal.bump_strength = look.bump
	ground_textures[surface] = [albedo, normal]
	return ground_textures[surface]


# Broad variation over tens of metres, shared by every surface.
func _macro_texture() -> NoiseTexture2D:
	if macro_texture == null:
		var noise := FastNoiseLite.new()
		noise.seed = 23
		noise.frequency = 0.012
		noise.fractal_octaves = 3
		macro_texture = NoiseTexture2D.new()
		macro_texture.width = 256
		macro_texture.height = 256
		macro_texture.seamless = true
		macro_texture.generate_mipmaps = true
		macro_texture.noise = noise
	return macro_texture


func _plain_ground_material(color: Color) -> StandardMaterial3D:
	if grain == null:
		var noise := FastNoiseLite.new()
		noise.seed = 7
		noise.frequency = 0.06
		noise.fractal_octaves = 4
		var ramp := Gradient.new()
		ramp.set_color(0, Color(0.62, 0.62, 0.62))
		ramp.set_color(1, Color(1.0, 1.0, 1.0))
		grain = NoiseTexture2D.new()
		grain.width = 512
		grain.height = 512
		grain.seamless = true
		grain.noise = noise
		grain.color_ramp = ramp
	var m := _material(color)
	m.albedo_texture = grain
	m.uv1_triplanar = true
	m.uv1_world_triplanar = true
	m.uv1_scale = Vector3(0.11, 0.11, 0.11)
	return m


func _surface_color(id: String) -> Color:
	return SURFACE_COLORS.get(id, Color(0.5, 0.5, 0.5))


# Loading in slices (D-195): with pace_us set, build() gives the frame back
# whenever it has run that long, so a VR headset keeps getting frames while
# the track is made. 0 builds it in one go. pace_mark, if set, is told each
# step's name (the startup bench's frame log).
var pace_us := 0
var pace_mark: Callable
var _pace_since := 0


func _pace(label: String) -> void:
	if pace_mark.is_valid():
		pace_mark.call(label)
	if pace_us > 0 and Time.get_ticks_usec() - _pace_since > pace_us:
		await get_tree().process_frame
		_pace_since = Time.get_ticks_usec()


# The same inside long loops: yields only when the slice is used up, and
# names the step only then.
func _tick(label: String) -> void:
	if pace_us > 0 and Time.get_ticks_usec() - _pace_since > pace_us:
		if pace_mark.is_valid():
			pace_mark.call("%s [script %.0f ms]" % [label, (Time.get_ticks_usec() - _pace_since) / 1000.0])
		await get_tree().process_frame
		_pace_since = Time.get_ticks_usec()


# Heights from the core in chunks, a tick between them (D-195): one call
# for the whole terrain grid took about 180 ms. Each point's height is its
# own, so the result is the same.
func _heights(points: PackedVector3Array, label: String, surface := false) -> PackedVector3Array:
	if pace_us <= 0:
		return sim_ref.surface_heights(points) if surface else sim_ref.ground_heights(points)
	var out := PackedVector3Array()
	out.resize(points.size())
	var k := 0
	while k < points.size():
		var n := mini(1024, points.size() - k)
		var part := points.slice(k, k + n)
		part = sim_ref.surface_heights(part) if surface else sim_ref.ground_heights(part)
		for q in range(n):
			out[k + q] = part[q]
		k += n
		await _tick(label)
	return out


func build(sim) -> void:
	_pace_since = Time.get_ticks_usec()
	var info: Dictionary = sim.track_info()
	var extent: float = info.get("ground_half_extent", 200.0)

	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(extent * 2.0, extent * 2.0)
	ground.mesh = plane
	ground.material_override = _ground_material(_surface_color(info.get("default_surface", "tarmac")), info.get("default_surface", "tarmac"))
	add_child(ground)
	ground_plane = ground
	sim_ref = sim
	has_terrain = info.get("has_terrain", false)
	ground.visible = not has_terrain
	# Grass out to the horizon around the drawn ground.
	var surround := MeshInstance3D.new()
	var surround_plane := PlaneMesh.new()
	surround_plane.size = Vector2(6000.0, 6000.0)
	surround.mesh = surround_plane
	surround.material_override = _ground_material(Color(0.30, 0.42, 0.22), "grass")
	surround.position.y = -0.03
	add_child(surround)

	var paths := {}
	for path in sim.track_paths():
		paths[path.id] = path
	if has_terrain:
		await _pace("track data")
		surround.position.y = await _build_terrain(paths, _surface_color(info.get("default_surface", "tarmac")))
		await _pace("terrain")
	elif Scenery.wants(info):
		# D-174: land and forest beyond the drivable square, for screenshots.
		var scenery := Scenery.new()
		add_child(scenery)
		await _pace("track data")
		await scenery.build(paths, extent, surround.position.y - 0.02)
		await _pace("scenery")

	# Regions are stacked slightly above the ground in the order the core
	# applies them, so later ones draw on top.
	var layer := 0.004
	for region in sim.track_regions():
		var color := _surface_color(region.surface)
		match region.kind:
			"rect":
				var box := MeshInstance3D.new()
				var mesh := BoxMesh.new()
				var height: float = maxf(region.ridge_height, 0.004)
				# The long axis of the region lies along local -Z (forward).
				mesh.size = Vector3(region.half_width * 2.0, height, region.half_length * 2.0)
				box.mesh = mesh
				box.material_override = _ground_material(color, region.surface)
				box.position = region.center + Vector3(0.0, layer + height * 0.5, 0.0)
				box.rotation.y = region.heading
				add_child(box)
			"circle":
				var disc := MeshInstance3D.new()
				var cyl := CylinderMesh.new()
				cyl.top_radius = region.radius
				cyl.bottom_radius = region.radius
				cyl.height = 0.004
				disc.mesh = cyl
				disc.material_override = _ground_material(color, region.surface)
				disc.position = region.center + Vector3(0.0, layer, 0.0)
				add_child(disc)
			"path":
				if paths.has(region.path):
					var strip := _path_strip(paths[region.path], region.from, region.to, region.half_width, layer)
					if strip:
						strip.material_override = _ground_material(color, region.surface)
						add_child(strip)
					if has_terrain and region.surface == "tarmac" and region.to - region.from > 150.0:
						await _build_runoff(paths[region.path], region, 7.0, 0.002)
			"kerb":
				if paths.has(region.path):
					await _build_kerb(paths[region.path], region)
		layer += 0.004
		await _pace("region " + str(region.kind))
	await _build_trackside(info, paths, sim.track_regions(), layer + 0.016)

	# Cones.
	var cone_mesh := CylinderMesh.new()
	cone_mesh.top_radius = 0.03
	cone_mesh.bottom_radius = 0.14
	cone_mesh.height = 0.45
	var band_mesh := CylinderMesh.new()
	band_mesh.top_radius = 0.072
	band_mesh.bottom_radius = 0.094
	band_mesh.height = 0.09
	var base_mesh := BoxMesh.new()
	base_mesh.size = Vector3(0.3, 0.02, 0.3)
	var white := _material(Color(0.95, 0.95, 0.95))
	for p in sim.track_cones():
		var cone := MeshInstance3D.new()
		cone.mesh = cone_mesh
		cone.material_override = _material(CONE_COLOR)
		cone.position = p + Vector3(0.0, 0.225, 0.0)
		# White band and a square base, as children so they tip over with it.
		var band := MeshInstance3D.new()
		band.mesh = band_mesh
		band.material_override = white
		band.position.y = 0.04
		cone.add_child(band)
		var base := MeshInstance3D.new()
		base.mesh = base_mesh
		base.material_override = _material(CONE_COLOR)
		base.position.y = -0.215
		cone.add_child(base)
		add_child(cone)
		cone_nodes.append(cone)
	cone_was_down.resize(cone_nodes.size())
	await _pace("cones")

	# Timing gates: two posts and a strip on the ground.
	for gate in sim.track_gates():
		var color := Color(0.2, 0.9, 0.3) if gate.kind == "start" else Color(0.95, 0.95, 0.95)
		for end in [gate.a, gate.b]:
			var post := MeshInstance3D.new()
			var post_mesh := CylinderMesh.new()
			post_mesh.top_radius = 0.06
			post_mesh.bottom_radius = 0.06
			post_mesh.height = 1.6
			post.mesh = post_mesh
			post.material_override = _material(color)
			post.position = end + Vector3(0.0, 0.8, 0.0)
			add_child(post)
		add_child(_ground_line(gate.a, gate.b, 0.25, color, layer + 0.01))

	# Painted markers.
	for marker in sim.track_markers():
		var paint := Color(0.92, 0.92, 0.88)
		if marker.kind == "line":
			add_child(_ground_line(marker.a, marker.b, 0.15, paint, layer + 0.008))
		elif marker.kind == "circle":
			var segments := 96
			for i in range(segments):
				var a0 := TAU * i / segments
				var a1 := TAU * (i + 1) / segments
				var p0: Vector3 = marker.center + Vector3(cos(a0), 0.0, sin(a0)) * marker.radius
				var p1: Vector3 = marker.center + Vector3(cos(a1), 0.0, sin(a1)) * marker.radius
				add_child(_ground_line(p0, p1, 0.15, paint, layer + 0.008))


# Terrain as a grid of heights asked from the core, covering the paths and a
# margin around them. Toward its edge it levels out to a plain just below
# its lowest point; the height of that plain is returned so the surrounding
# plane can meet it. Drawing only.
func _build_terrain(paths: Dictionary, color: Color) -> float:
	var lo := Vector2(INF, INF)
	var hi := Vector2(-INF, -INF)
	for id in paths:
		var path_points: PackedVector3Array = paths[id].points
		for p in path_points:
			lo.x = minf(lo.x, p.x)
			lo.y = minf(lo.y, p.z)
			hi.x = maxf(hi.x, p.x)
			hi.y = maxf(hi.y, p.z)
	var margin := 350.0
	var step := 5.0
	lo -= Vector2(margin, margin)
	hi += Vector2(margin, margin)
	var nx := int(ceil((hi.x - lo.x) / step)) + 1
	var nz := int(ceil((hi.y - lo.y) / step)) + 1
	var points := PackedVector3Array()
	points.resize(nx * nz)
	for j in range(nz):
		await _tick("terrain")
		for i in range(nx):
			points[j * nx + i] = Vector3(lo.x + i * step, 0.0, lo.y + j * step)
	points = await _heights(points, "terrain")
	# Level the edge of the grid out to a plain just below the lowest point.
	var far := INF
	for p in points:
		far = minf(far, p.y)
	far -= 1.0
	for k in range(points.size()):
		if (k & 63) == 0:
			await _tick("terrain")
		var p := points[k]
		var edge := minf(minf(p.x - lo.x, hi.x - p.x), minf(p.z - lo.y, hi.y - p.z))
		var t := clampf(edge / (margin * 0.6), 0.0, 1.0)
		t = t * t * (3.0 - 2.0 * t)
		p.y = lerpf(far, p.y, t) - TERRAIN_DROP
		points[k] = p
	var normals := PackedVector3Array()
	normals.resize(nx * nz)
	var indices := PackedInt32Array()
	for j in range(nz):
		await _tick("terrain")
		for i in range(nx):
			var k := j * nx + i
			var west := points[k - 1].y if i > 0 else points[k].y
			var east := points[k + 1].y if i < nx - 1 else points[k].y
			var north := points[k - nx].y if j > 0 else points[k].y
			var south := points[k + nx].y if j < nz - 1 else points[k].y
			normals[k] = Vector3(west - east, 2.0 * step, north - south).normalized()
			if i < nx - 1 and j < nz - 1:
				indices.append_array(PackedInt32Array([k, k + 1, k + nx, k + 1, k + nx + 1, k + nx]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	var patches := FastNoiseLite.new()
	patches.seed = 11
	patches.frequency = 0.012
	var low := INF
	var high := -INF
	for p in points:
		low = minf(low, p.y)
		high = maxf(high, p.y)
	var colors := PackedColorArray()
	colors.resize(points.size())
	for k in range(points.size()):
		if (k & 63) == 0:
			await _tick("terrain")
		var p := points[k]
		var slope := 1.0 - normals[k].y
		colors[k] = _terrain_color(color, p.y, low + 1.0, high, slope * 4.0, patches.get_noise_2d(p.x, p.z) + 0.2)
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var terrain_material := _ground_material(Color(1, 1, 1), "grass", true)
	instance.material_override = terrain_material
	add_child(instance)
	return far - TERRAIN_DROP - 0.05


# A flat strip of the given half-width along part of a path, optionally
# shifted sideways by `offset` (positive to the right of travel).
func _path_strip(path: Dictionary, from: float, to: float, half_width: float, height: float, offset: float = 0.0) -> MeshInstance3D:
	var points: PackedVector3Array = path.points
	var distances: PackedFloat32Array = path.distances
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var indices := PackedInt32Array()
	var count := points.size()
	for i in range(count):
		if distances[i] < from - 1.0 or distances[i] > to + 1.0:
			continue
		var ahead: Vector3 = points[mini(i + 1, count - 1)] - points[maxi(i - 1, 0)]
		ahead.y = 0.0
		if ahead.length() < 0.0001:
			continue
		ahead = ahead.normalized()
		var side := Vector3(-ahead.z, 0.0, ahead.x)
		var base: Vector3 = points[i] + Vector3(0.0, height, 0.0) + side * offset
		vertices.append(base - side * half_width)
		vertices.append(base + side * half_width)
		normals.append(Vector3.UP)
		normals.append(Vector3.UP)
	if has_terrain:
		# Put both edges on the banked road surface.
		vertices = sim_ref.ground_heights(vertices)
		for k in range(vertices.size()):
			var v := vertices[k]
			v.y += height
			vertices[k] = v
	var rows := vertices.size() / 2
	if rows < 2:
		return null
	for r in range(rows - 1):
		var a := r * 2
		# Clockwise seen from above, which is Godot's front face, so the strip
		# is lit from above.
		indices.append_array(PackedInt32Array([a, a + 2, a + 1, a + 1, a + 2, a + 3]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	return instance


# A thin painted line on the ground between two points.
func _ground_line(a: Vector3, b: Vector3, width: float, color: Color, height: float) -> MeshInstance3D:
	var line := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	var length := a.distance_to(b)
	mesh.size = Vector3(width, 0.004, maxf(length, 0.01))
	line.mesh = mesh
	line.material_override = _material(color)
	line.position = (a + b) * 0.5 + Vector3(0.0, height, 0.0)
	var direction := b - a
	line.rotation.y = atan2(-direction.x, -direction.z)
	return line


# Tips over cones the core reports as knocked down.
func update_cones(down: PackedByteArray) -> void:
	for i in range(mini(down.size(), cone_nodes.size())):
		if down[i] == cone_was_down[i]:
			continue
		cone_was_down[i] = down[i]
		var cone: MeshInstance3D = cone_nodes[i]
		if down[i] == 1:
			cone.rotation.x = PI * 0.5
			cone.position.y = 0.14
			cone.material_override = _material(CONE_DOWN_COLOR)
		else:
			cone.rotation.x = 0.0
			cone.position.y = 0.225
			cone.material_override = _material(CONE_COLOR)


# Points every `step` metres along a path.
func _sample_path(path: Dictionary, step: float) -> PackedVector3Array:
	var points: PackedVector3Array = path.points
	var distances: PackedFloat32Array = path.distances
	var out := PackedVector3Array()
	if points.size() < 2:
		return out
	var total: float = distances[distances.size() - 1]
	var i := 0
	var s := 0.0
	while s <= total:
		while i < distances.size() - 2 and distances[i + 1] < s:
			i += 1
		var span: float = distances[i + 1] - distances[i]
		var u := 0.0 if span <= 0.0 else clampf((s - distances[i]) / span, 0.0, 1.0)
		out.append(points[i].lerp(points[i + 1], u))
		s += step
	return out


# Trackside furniture that helps a driver judge distance and speed: painted
# edge lines, distance boards before the corners that end a straight, rubber
# on the fast line, and the trees and barriers the core placed. The trees
# and barriers are solid in the core; the rest is drawing only.
func _build_trackside(info: Dictionary, paths: Dictionary, regions: Array, height: float) -> void:
	var paint := _material(Color(0.93, 0.93, 0.90))
	for region in regions:
		if region.kind != "path" or region.surface != "tarmac" or not paths.has(region.path):
			continue
		if region.to - region.from < 150.0:
			continue
		for side in [-1.0, 1.0]:
			var line := _path_strip(paths[region.path], region.from, region.to, 0.08, height, side * (region.half_width - 0.3))
			if line:
				line.material_override = paint
				add_child(line)
		await _build_boards(paths[region.path], region)
		await _pace("boards")
		await _build_rubber(paths[region.path], region, height - 0.006)
		await _pace("rubber")
	await _build_trees()
	await _pace("trees")
	if Trackside.wanted():
		var detail := Trackside.new()
		add_child(detail)
		await detail.build(self, paths, info)
		await _pace("trackside detail")
		# The detail's ground mesh, over the relief, replaces the level plane.
		if info.get("has_relief", false) and not has_terrain:
			ground_plane.visible = false
	_build_walls()
	await _pace("walls")


func _wrap_index(k: int, n: int, closed: bool) -> int:
	return posmod(k, n) if closed else clampi(k, 0, n - 1)


# Distance boards 150, 100 and 50 m before each real corner that follows a
# straight, on the outside of the corner.
func _build_boards(path: Dictionary, region: Dictionary) -> void:
	var step := 5.0
	var pts := _sample_path(path, step)
	var n := pts.size()
	if n < 40:
		return
	var closed: bool = pts[0].distance_to(path.points[path.points.size() - 1]) < 3.0
	var turn := PackedFloat32Array()
	turn.resize(n)
	for j in range(n):
		var before := pts[j] - pts[_wrap_index(j - 1, n, closed)]
		var after := pts[_wrap_index(j + 1, n, closed)] - pts[j]
		var a := Vector2(before.x, before.z)
		var b := Vector2(after.x, after.z)
		turn[j] = a.angle_to(b) if a.length() > 0.5 and b.length() > 0.5 else 0.0
	var corner_turn := step / 250.0
	for j in range(n):
		if absf(turn[j]) <= corner_turn or absf(turn[_wrap_index(j - 1, n, closed)]) > corner_turn:
			continue
		# Length of the straight before this corner entry.
		var straight := 0
		while straight < 60 and absf(turn[_wrap_index(j - 1 - straight, n, closed)]) <= corner_turn:
			if not closed and j - 1 - straight <= 0:
				break
			straight += 1
		var straight_m := straight * step
		if straight_m < 100.0:
			continue
		# How far the corner turns in all.
		var total := 0.0
		var k := 0
		while k < 80 and absf(turn[_wrap_index(j + k, n, closed)]) > corner_turn:
			total += turn[_wrap_index(j + k, n, closed)]
			k += 1
		if absf(total) < 0.5:
			continue
		for distance in [150, 100, 50]:
			await _tick("boards")
			if distance > straight_m - 20.0:
				continue
			var at := _wrap_index(j - int(distance / step), n, closed)
			var ahead: Vector3 = pts[_wrap_index(at + 1, n, closed)] - pts[at]
			ahead.y = 0.0
			if ahead.length() < 0.5:
				continue
			ahead = ahead.normalized()
			var right := Vector3(-ahead.z, 0.0, ahead.x)
			# A positive total is a right-hand corner; the board goes on the left.
			var outside := right * -signf(total)
			_board(pts[at] + outside * (region.half_width + 1.8), ahead, str(distance))


func _board(at: Vector3, travel: Vector3, text: String) -> void:
	var ground: Vector3 = sim_ref.ground_heights(PackedVector3Array([at]))[0]
	var node := Node3D.new()
	add_child(node)
	node.position = Vector3(at.x, ground.y if has_terrain else at.y, at.z)
	# -Z points the way the cars travel, so +Z faces the driver.
	node.basis = Basis.looking_at(travel, Vector3.UP)
	var panel := MeshInstance3D.new()
	var panel_mesh := BoxMesh.new()
	panel_mesh.size = Vector3(1.5, 0.8, 0.05)
	panel.mesh = panel_mesh
	panel.material_override = _material(Color(0.96, 0.96, 0.94))
	panel.position.y = 1.35
	node.add_child(panel)
	for side in [-0.6, 0.6]:
		var post := MeshInstance3D.new()
		var post_mesh := BoxMesh.new()
		post_mesh.size = Vector3(0.07, 1.4, 0.07)
		post.mesh = post_mesh
		post.material_override = _material(Color(0.45, 0.45, 0.47))
		post.position = Vector3(side, 0.7, -0.03)
		node.add_child(post)
	var label := Label3D.new()
	label.text = text
	label.font_size = 220
	label.pixel_size = 0.003
	label.outline_size = 0
	label.modulate = Color(0.05, 0.05, 0.05)
	label.position = Vector3(0.0, 1.35, 0.035)
	node.add_child(label)


func _tree_mesh() -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.16
	trunk.bottom_radius = 0.24
	trunk.height = 2.4
	trunk.radial_segments = 6
	trunk.rings = 1
	var crown := CylinderMesh.new()
	crown.top_radius = 0.0
	crown.bottom_radius = 1.7
	crown.height = 5.2
	crown.radial_segments = 7
	crown.rings = 1
	for part in [[trunk, 0.6, Color(0.30, 0.21, 0.13)], [crown, 4.2, Color(0.13, 0.30, 0.14)]]:
		var tool := SurfaceTool.new()
		tool.begin(Mesh.PRIMITIVE_TRIANGLES)
		tool.append_from(part[0], 0, Transform3D(Basis.IDENTITY, Vector3(0.0, part[1], 0.0)))
		tool.commit(mesh)
		mesh.surface_set_material(mesh.get_surface_count() - 1, _material(part[2]))
	return mesh


# The trees the core placed. They are solid there: each trunk is drawn at
# the radius the car collides with.
# Where the trees were drawn, for cameras that keep out of them (D-199).
var tree_spots := PackedVector3Array()
var tree_sizes := PackedFloat32Array()


func _build_trees() -> void:
	if not sim_ref.has_method("track_trees"):
		return
	var spots: PackedVector3Array = sim_ref.track_trees()
	var sizes: PackedFloat32Array = sim_ref.track_tree_sizes()
	if spots.is_empty():
		return
	tree_spots = spots
	tree_sizes = sizes
	var rng := RandomNumberGenerator.new()
	rng.seed = 20
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.mesh = _tree_mesh()
	multi.instance_count = spots.size()
	for i in range(spots.size()):
		if (i & 255) == 0:
			await _tick("trees")
		var size: float = sizes[i]
		var basis := Basis(Vector3.UP, rng.randf_range(0.0, TAU)).scaled(Vector3(size, size, size))
		multi.set_instance_transform(i, Transform3D(basis, spots[i] - Vector3(0.0, 0.3, 0.0)))
	var instance := MultiMeshInstance3D.new()
	instance.multimesh = multi
	add_child(instance)


# Barriers: a rail on posts along each solid piece.
func _build_walls() -> void:
	if not sim_ref.has_method("track_walls"):
		return
	var ends: PackedVector3Array = sim_ref.track_walls()
	var rail := _material(Color(0.78, 0.79, 0.80))
	var stripe := _material(Color(0.80, 0.16, 0.14))
	for i in range(0, ends.size() - 1, 2):
		if tyre_pieces.has(i):
			continue
		var a := ends[i]
		var b := ends[i + 1]
		var length := a.distance_to(b)
		if length < 0.01:
			continue
		var piece := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		# As thick as the solid barrier in the core.
		mesh.size = Vector3(0.5, 0.75, length)
		piece.mesh = mesh
		piece.material_override = stripe if (i / 2) % 2 == 0 else rail
		add_child(piece)
		piece.look_at_from_position((a + b) * 0.5 + Vector3(0.0, 0.375, 0.0), b + Vector3(0.0, 0.375, 0.0), Vector3.UP)


# One pass count of smoothing on the lateral offsets `d` of a line through
# the points `q + side * d`: each offset moves to where the line bends
# least, within the track's width. Repeated, this approaches the line of
# least curvature, which is close to the line a driver would take.
func _relax(q: PackedVector2Array, side: PackedVector2Array, d: PackedFloat32Array, limit: float, closed: bool, passes: int) -> void:
	var n := q.size()
	if n < 6:
		return
	for pass_index in range(passes):
		await _tick("rubber line")
		for i in range(n):
			if not closed and (i < 2 or i > n - 3):
				continue
			var a := posmod(i - 2, n)
			var b := posmod(i - 1, n)
			var c := posmod(i + 1, n)
			var e := posmod(i + 2, n)
			var near := q[b] + side[b] * d[b] + q[c] + side[c] * d[c]
			var far := q[a] + side[a] * d[a] + q[e] + side[e] * d[e]
			d[i] = clampf(((near * 4.0 - far) / 6.0 - q[i]).dot(side[i]), -limit, limit)


# Dark rubber laid along the line of least curvature through a paved
# region, heavier where the line turns hardest. It shows where the fast
# line runs; it is drawn only and does not change grip.
func _build_rubber(path: Dictionary, region: Dictionary, height: float) -> void:
	var step := 8.0
	var pts := _sample_path(path, step)
	var closed: bool = pts.size() > 2 and pts[0].distance_to(path.points[path.points.size() - 1]) < 3.0
	if closed and pts[pts.size() - 1].distance_to(pts[0]) < step * 0.5:
		pts.remove_at(pts.size() - 1)
	var n := pts.size()
	if n < 24:
		return
	var q := PackedVector2Array()
	var side := PackedVector2Array()
	for i in range(n):
		if (i & 63) == 0:
			await _tick("rubber")
		q.append(Vector2(pts[i].x, pts[i].z))
		var ahead: Vector3 = pts[_wrap_index(i + 1, n, closed)] - pts[_wrap_index(i - 1, n, closed)]
		side.append(Vector2(-ahead.z, ahead.x).normalized())
	var limit: float = maxf(region.half_width - 1.7, 0.0)
	# Coarse to fine, so long corners settle without thousands of passes.
	var d := PackedFloat32Array()
	for stride in [4, 2, 1]:
		var level_q := PackedVector2Array()
		var level_side := PackedVector2Array()
		for i in range(0, n, stride):
			level_q.append(q[i])
			level_side.append(side[i])
		var m := level_q.size()
		var level_d := PackedFloat32Array()
		level_d.resize(m)
		for j in range(m):
			if (j & 63) == 0:
				await _tick("rubber")
			if d.is_empty():
				level_d[j] = 0.0
			elif j % 2 == 0:
				level_d[j] = d[mini(j / 2, d.size() - 1)]
			else:
				var next := posmod(j / 2 + 1, d.size()) if closed else mini(j / 2 + 1, d.size() - 1)
				level_d[j] = (d[j / 2] + d[next]) * 0.5
		await _relax(level_q, level_side, level_d, limit, closed, 400 / stride)
		d = level_d
	# The line, the direction across it and how hard it turns at each point.
	var line := PackedVector2Array()
	var across := PackedVector2Array()
	var bend := PackedFloat32Array()
	for i in range(n):
		if (i & 63) == 0:
			await _tick("rubber")
		line.append(q[i] + side[i] * d[i])
	for i in range(n):
		if (i & 63) == 0:
			await _tick("rubber")
		var before := line[i] - line[_wrap_index(i - 1, n, closed)]
		var after := line[_wrap_index(i + 1, n, closed)] - line[i]
		var turning := before.length() > 0.1 and after.length() > 0.1
		bend.append(clampf(absf(before.angle_to(after)) / step * 45.0, 0.0, 1.0) if turning else 0.0)
		across.append(Vector2(-(before + after).y, (before + after).x).normalized())
	var first := maxi(int(ceil(region.from / step)), 0)
	var last := mini(int(floor(region.to / step)), n - 1)
	var rows := last - first + 1
	if rows < 2:
		return
	var whole_lap: bool = closed and region.to - region.from > (n - 2) * step
	var rng := RandomNumberGenerator.new()
	rng.seed = 31
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	# A wide, soft band: years of cars on roughly the same line. Darkest
	# under the two wheel tracks, fading to nothing at its edges, uneven
	# along its length and heavier where the line turns hardest.
	var band_offsets := [-2.1, -1.2, -0.35, 0.35, 1.2, 2.1]
	var band_weights := [0.0, 1.0, 0.7, 0.7, 1.0, 0.0]
	var columns := band_offsets.size()
	for i in range(first, last + 1):
		if (i & 63) == 0:
			await _tick("rubber")
		# Darker with the trackside detail (D-181): a rubbered-in line.
		var wear := (0.20 + 0.20 * bend[i]) * rng.randf_range(0.75, 1.0)
		if Trackside.wanted():
			wear *= 1.5
		for c in range(columns):
			var p: Vector2 = line[i] + across[i] * band_offsets[c]
			vertices.append(Vector3(p.x, pts[i].y, p.y))
			colors.append(Color(0.03, 0.03, 0.03, wear * band_weights[c]))
	var joins := rows if whole_lap else rows - 1
	for r in range(joins):
		if (r & 63) == 0:
			await _tick("rubber")
		var a := r * columns
		var b := ((r + 1) % rows) * columns
		for c in range(columns - 1):
			indices.append_array(PackedInt32Array([a + c, b + c, a + c + 1, a + c + 1, b + c, b + c + 1]))
	# Single dark streaks on top: one car's tire each, of different lengths
	# and a little off the line, most of them in the corners.
	var streaks := int(rows * 0.6)
	for k in range(streaks):
		await _tick("rubber")
		var start := rng.randi_range(first, last)
		if rng.randf() > 0.2 + 0.8 * bend[start]:
			continue
		var length := rng.randi_range(2, 9)
		var offset := rng.randf_range(-1.7, 1.7)
		var half := rng.randf_range(0.10, 0.16)
		var dark := rng.randf_range(0.12, 0.32)
		var base := vertices.size()
		var made := 0
		for j in range(length + 1):
			var i := start + j
			if i > last:
				if not whole_lap:
					break
				i = first + (i - last - 1)
			# Fade in and out at the ends.
			var fade := 0.0 if j == 0 or j == length else 1.0
			for edge in [-half, half]:
				var p: Vector2 = line[i] + across[i] * (offset + edge)
				vertices.append(Vector3(p.x, pts[i].y, p.y))
				colors.append(Color(0.02, 0.02, 0.02, dark * fade))
			made += 1
		for r in range(made - 1):
			if (r & 63) == 0:
				await _tick("rubber")
			var a := base + r * 2
			indices.append_array(PackedInt32Array([a, a + 2, a + 1, a + 1, a + 2, a + 3]))
	if has_terrain:
		vertices = await _heights(vertices, "rubber")
	for k in range(vertices.size()):
		if (k & 63) == 0:
			await _tick("rubber")
		var v := vertices[k]
		v.y += height
		vertices[k] = v
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)


# A raised kerb, drawn exactly where the core puts it: points across its
# width at every metre along, with their heights asked from the core, so the
# drawn top is the surface the tires roll on. Red and white blocks.
func _build_kerb(path: Dictionary, region: Dictionary) -> void:
	var pts := _sample_path(path, 1.0)
	var n := pts.size()
	var first := maxi(int(ceil(region.from)), 0)
	var last := mini(int(floor(region.to)), n - 1)
	if last - first < 1:
		return
	var side: float = region.side
	var inner: float = region.inner
	var width: float = region.width
	# Fractions across the width where the profile changes slope.
	var across := [0.0, 0.3, 0.85, 1.0]
	var points := PackedVector3Array()
	for i in range(first, last + 1):
		await _tick("kerb")
		var ahead: Vector3 = pts[mini(i + 1, n - 1)] - pts[maxi(i - 1, 0)]
		ahead.y = 0.0
		ahead = ahead.normalized()
		# Godot's left of travel, matching the core's positive offset.
		var left := Vector3(ahead.z, 0.0, -ahead.x)
		for f in across:
			points.append(pts[i] + left * side * (inner + width * f))
	points = await _heights(points, "kerb", true)
	var columns := across.size()
	var rows := last - first + 1
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	var red := Color(0.78, 0.12, 0.10)
	var white := Color(0.92, 0.92, 0.90)
	var painted: bool = region.surface == "painted_line"
	# Wear (D-181): rubber where the tyres run over it, heaviest on the side
	# nearest the road and uneven along it, and dust along its outer edge.
	var wear := FastNoiseLite.new()
	wear.seed = 7 + first
	wear.frequency = 0.15
	var plain := painted or "--no-trackside" in OS.get_cmdline_user_args()
	for r in range(rows - 1):
		await _tick("kerb")
		# Blocks two metres long.
		# A painted line (D-156) is all white; a kerb in two-metre blocks.
		var color := white if painted or ((first + r) / 2) % 2 != 0 else red
		for c in range(columns - 1):
			for corner in [[r, c], [r + 1, c], [r, c + 1], [r, c + 1], [r + 1, c], [r + 1, c + 1]]:
				vertices.append(points[corner[0] * columns + corner[1]] + Vector3(0.0, KERB_LIFT, 0.0))
				colors.append(color if plain else _kerb_wear(color, across[corner[1]], first + corner[0], wear))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	var tool := SurfaceTool.new()
	tool.create_from_arrays(arrays, Mesh.PRIMITIVE_TRIANGLES)
	tool.generate_normals()
	var instance := MeshInstance3D.new()
	instance.mesh = tool.commit()
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.roughness = 0.7
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	instance.material_override = material
	add_child(instance)


# A kerb block's colour at `across` (0 at the road side, 1 at the outer
# edge) and `along` metres down the path (D-181).
func _kerb_wear(color: Color, across: float, along: float, noise: FastNoiseLite) -> Color:
	var n := noise.get_noise_2d(along, across * 4.0)
	var rubber := clampf(0.5 - 0.45 * across + 0.45 * n, 0.0, 0.7)
	var worn := color.lerp(Color(0.07, 0.07, 0.07), rubber)
	var dust := clampf((across - 0.75) * 3.0, 0.0, 1.0) * (0.15 + 0.15 * noise.get_noise_2d(along + 300.0, 0.0))
	return worn.lerp(Color(0.55, 0.50, 0.42), dust)


# Mown grass beside a paved road out to `reach` metres from its edge: bands
# of lighter and darker green along the road, as a mower leaves them. Paint
# only; the ground there is whatever the core says.
func _build_runoff(path: Dictionary, region: Dictionary, reach: float, height: float) -> void:
	var step := 3.0
	var pts := _sample_path(path, step)
	var n := pts.size()
	if n < 2:
		return
	var half: float = region.half_width
	var points := PackedVector3Array()
	var rows := 0
	for i in range(n):
		if (i & 63) == 0:
			await _tick("run-off")
		var s := i * step
		if s < region.from or s > region.to:
			continue
		var ahead: Vector3 = pts[mini(i + 1, n - 1)] - pts[maxi(i - 1, 0)]
		ahead.y = 0.0
		ahead = ahead.normalized()
		var left := Vector3(ahead.z, 0.0, -ahead.x)
		for offset in [-(half + reach), -half, half, half + reach]:
			points.append(pts[i] + left * offset)
		rows += 1
	if rows < 2:
		return
	if has_terrain:
		points = await _heights(points, "run-off")
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	var light := Color(0.35, 0.49, 0.24)
	var dark := Color(0.31, 0.45, 0.21)
	for r in range(rows - 1):
		if (r & 63) == 0:
			await _tick("run-off")
		# Bands six metres long.
		var color := light if (r * int(step) / 6) % 2 == 0 else dark
		for pair in [[0, 1], [2, 3]]:
			var a := points[r * 4 + pair[0]]
			var b := points[r * 4 + pair[1]]
			var d := points[(r + 1) * 4 + pair[0]]
			var e := points[(r + 1) * 4 + pair[1]]
			for v in [a, d, b, b, d, e]:
				vertices.append(v + Vector3(0.0, height, 0.0))
				colors.append(color)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	var tool := SurfaceTool.new()
	tool.create_from_arrays(arrays, Mesh.PRIMITIVE_TRIANGLES)
	tool.generate_normals()
	var instance := MeshInstance3D.new()
	instance.mesh = tool.commit()
	var material := _ground_material(Color(1, 1, 1), "grass", true)
	instance.material_override = material
	add_child(instance)


# Colour for a terrain point: drier and paler higher up, darker in hollows,
# browner on steep ground, with broad patches from low-frequency noise.
func _terrain_color(base: Color, height: float, low: float, high: float, slope: float, patch: float) -> Color:
	var t := clampf((height - low) / maxf(high - low, 1.0), 0.0, 1.0)
	var grass := base.lerp(Color(0.46, 0.50, 0.30), t * 0.6)
	grass = grass.darkened(0.12 * (1.0 - t))
	grass = grass.lerp(Color(0.42, 0.36, 0.26), clampf((slope - 0.18) * 3.0, 0.0, 0.7))
	return grass.lerp(Color(0.24, 0.36, 0.17), clampf(patch, 0.0, 1.0) * 0.45)
