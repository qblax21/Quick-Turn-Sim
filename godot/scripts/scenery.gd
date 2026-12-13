# SPDX-License-Identifier: Apache-2.0
# Backdrop scenery for screenshots (D-174), drawing only. The car can drive
# anywhere on a flat track's ground square (`ground_half_extent`), so inside
# it nothing changes: no shaped ground and nothing that looks solid but is
# not. Beyond the square the land rises, higher the further it is from the
# nearest road edge, and carries instanced low-poly trees and rocks: whole
# trees near, two crossed cards (impostors) far, dither-faded between. Every
# texture comes from one atlas painted at start-up, so nothing is added to
# the download but this script. Seeded, so it is the same every run.
extends Node3D

# Tracks that get it.
const TRACKS := ["harrow_drift_park"]
# Out to here from the centre, m; the camera sees 3000.
const REACH := 2400.0
const STEP := 40.0
# A road's half-width for the edge distance, m (Harrow's limits are 8.2).
const ROAD_HALF := 10.0
const CHUNK := 1200.0
# Whole trees to here, cards from TREE_CARD_FROM, dithered between, m.
const TREE_NEAR := 520.0
const TREE_CARD_FROM := 440.0
const ATLAS := 128  # pixels per tile; 4 tiles in a row

var atlas: ImageTexture
var noise := FastNoiseLite.new()


static func wants(info: Dictionary) -> bool:
	# --no-scenery leaves it out, for measuring what it costs.
	if "--no-scenery" in OS.get_cmdline_user_args():
		return false
	return info.get("id", "") in TRACKS and not info.get("has_terrain", false)


func build(paths: Dictionary, extent: float, base_y: float) -> void:
	var t0 := Time.get_ticks_msec()
	noise.seed = 172
	noise.frequency = 0.0021
	noise.fractal_octaves = 3
	atlas = await _paint_atlas()
	var road := _road_samples(paths)
	var land := await _build_land(road, extent, base_y)
	await _build_forest(land, extent, base_y)
	print_verbose("scenery: built in %d ms, %d nodes" % [Time.get_ticks_msec() - t0, get_child_count()])


# Points along every path, 10 m apart, in the ground plane (x, z).
func _road_samples(paths: Dictionary) -> PackedVector2Array:
	var out := PackedVector2Array()
	for id in paths:
		var pts: PackedVector3Array = paths[id].points
		var last := Vector2(INF, INF)
		for p in pts:
			var q := Vector2(p.x, p.z)
			if q.distance_to(last) >= 10.0:
				out.append(q)
				last = q
	return out


# Land height at (x, z): 0 inside the square, then rising with distance from
# the square's edge, by more the further from a road edge. `road_d` is that
# road-edge distance, m.
func _height(x: float, z: float, road_d: float, extent: float) -> float:
	var outside := maxf(absf(x), absf(z)) - extent
	if outside <= 0.0:
		return 0.0
	var ramp := smoothstep(0.0, 260.0, outside)
	var away := clampf((road_d - 120.0) / 900.0, 0.15, 1.0)
	var hill := 0.5 + 0.5 * noise.get_noise_2d(x, z)
	# Down again toward the grid's edge, to meet the plain beyond it.
	var fade := smoothstep(REACH, REACH - 450.0, maxf(absf(x), absf(z)))
	return ramp * away * fade * (8.0 + 70.0 * hill * hill)


# The grid of the land: heights and road-edge distances, by a two-pass
# chamfer distance over the grid, stamped from the road samples.
func _build_land(road: PackedVector2Array, extent: float, base_y: float) -> Dictionary:
	var n := int(2.0 * REACH / STEP) + 1
	var dist := PackedFloat32Array()
	dist.resize(n * n)
	dist.fill(1.0e9)
	for q in road:
		var i := int(round((q.x + REACH) / STEP))
		var j := int(round((q.y + REACH) / STEP))
		if i >= 0 and i < n and j >= 0 and j < n:
			dist[j * n + i] = 0.0
	var diag := STEP * sqrt(2.0)
	for j in range(n):
		await get_parent()._tick("scenery")
		for i in range(n):
			var k := j * n + i
			var d := dist[k]
			if i > 0: d = minf(d, dist[k - 1] + STEP)
			if j > 0:
				d = minf(d, dist[k - n] + STEP)
				if i > 0: d = minf(d, dist[k - n - 1] + diag)
				if i < n - 1: d = minf(d, dist[k - n + 1] + diag)
			dist[k] = d
	for j in range(n - 1, -1, -1):
		await get_parent()._tick("scenery")
		for i in range(n - 1, -1, -1):
			var k := j * n + i
			var d := dist[k]
			if i < n - 1: d = minf(d, dist[k + 1] + STEP)
			if j < n - 1:
				d = minf(d, dist[k + n] + STEP)
				if i < n - 1: d = minf(d, dist[k + n + 1] + diag)
				if i > 0: d = minf(d, dist[k + n - 1] + diag)
			dist[k] = d
	var points := PackedVector3Array()
	points.resize(n * n)
	for j in range(n):
		await get_parent()._tick("scenery")
		for i in range(n):
			var k := j * n + i
			var x := -REACH + i * STEP
			var z := -REACH + j * STEP
			dist[k] = maxf(dist[k] - ROAD_HALF, 0.0)
			points[k] = Vector3(x, base_y + _height(x, z, dist[k], extent), z)
	var normals := PackedVector3Array()
	normals.resize(n * n)
	var colors := PackedColorArray()
	colors.resize(n * n)
	var indices := PackedInt32Array()
	for j in range(n):
		await get_parent()._tick("scenery")
		for i in range(n):
			var k := j * n + i
			var w := points[k - 1].y if i > 0 else points[k].y
			var e := points[k + 1].y if i < n - 1 else points[k].y
			var no := points[k - n].y if j > 0 else points[k].y
			var so := points[k + n].y if j < n - 1 else points[k].y
			normals[k] = Vector3(w - e, 2.0 * STEP, no - so).normalized()
			var rise := points[k].y - base_y
			var patch := 0.5 + 0.5 * noise.get_noise_2d(points[k].x * 3.1, points[k].z * 3.1)
			var grass := Color(0.30, 0.42, 0.22).lerp(Color(0.38, 0.47, 0.25), patch)
			var slope := clampf((1.0 - normals[k].y) * 5.0, 0.0, 1.0)
			colors[k] = grass.lerp(Color(0.40, 0.37, 0.30), slope * 0.6).lerp(Color(0.46, 0.50, 0.33), clampf(rise / 90.0, 0.0, 0.4))
			if i < n - 1 and j < n - 1:
				indices.append_array(PackedInt32Array([k, k + 1, k + n, k + 1, k + n + 1, k + n]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = points
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.roughness = 0.95
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	inst.material_override = m
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)
	return {"n": n, "points": points, "dist": dist}


# Trees and rocks on the land outside the square, chunked so each chunk's
# whole trees can be culled past TREE_NEAR and its cards before it.
func _build_forest(land: Dictionary, extent: float, base_y: float) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 172
	var tree_mesh := _tree_mesh()
	var card_mesh := _card_mesh()
	var rock_mesh := _rock_mesh()
	var chunks := {}  # Vector2i -> [trees, rocks]
	var n: int = land.n
	var pts: PackedVector3Array = land.points
	var dist: PackedFloat32Array = land.dist
	for j in range(n - 1):
		await get_parent()._tick("scenery")
		for i in range(n - 1):
			var k := j * n + i
			var p := pts[k]
			var outside := maxf(absf(p.x), absf(p.z)) - extent
			if outside < 25.0:
				continue
			var wood := 0.5 + 0.5 * noise.get_noise_2d(p.x * 2.0 + 500.0, p.z * 2.0)
			var tries := int(wood * wood * 7.0) if dist[k] > 60.0 else 0
			var key := Vector2i(int(floor(p.x / CHUNK)), int(floor(p.z / CHUNK)))
			if not chunks.has(key):
				chunks[key] = [[], []]
			for t in range(tries + 1):
				var u := rng.randf()
				var v := rng.randf()
				var x := p.x + u * STEP
				var z := p.z + v * STEP
				# Bilinear height of the cell.
				var y := lerpf(lerpf(p.y, pts[k + 1].y, u), lerpf(pts[k + n].y, pts[k + n + 1].y, u), v)
				var s := rng.randf_range(0.8, 1.5)
				var basis := Basis(Vector3.UP, rng.randf_range(0.0, TAU)).scaled(Vector3(s, s, s))
				if t < tries:
					chunks[key][0].append(Transform3D(basis, Vector3(x, y - 0.2, z)))
				elif rng.randf() < 0.35:
					var r := rng.randf_range(0.6, 2.4)
					var rb := Basis.from_euler(Vector3(rng.randf() * 0.6, rng.randf() * TAU, rng.randf() * 0.6)).scaled(Vector3(r * 1.3, r * 0.7, r))
					chunks[key][1].append(Transform3D(rb, Vector3(x, y - 0.2 * r, z)))
	var tree_mat := _atlas_material(false)
	tree_mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
	tree_mat.distance_fade_min_distance = TREE_NEAR
	tree_mat.distance_fade_max_distance = TREE_CARD_FROM
	var card_mat := _atlas_material(true)
	card_mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
	card_mat.distance_fade_min_distance = TREE_CARD_FROM
	card_mat.distance_fade_max_distance = TREE_NEAR
	var rock_mat := _atlas_material(false)
	# The cards in one piece: they fade in by distance per pixel, and four
	# triangles a tree cost less than a draw call per chunk.
	var all_trees: Array = []
	for key in chunks:
		all_trees.append_array(chunks[key][0])
	if all_trees.size() > 0:
		await _multi(card_mesh, card_mat, all_trees, 0.0, 0.0)
	# Rocks in one piece too: a few triangles each.
	var all_rocks: Array = []
	for key in chunks:
		all_rocks.append_array(chunks[key][1])
		var trees: Array = chunks[key][0]
		if trees.size() > 0:
			await _multi(tree_mesh, tree_mat, trees, 0.0, TREE_NEAR + 40.0)
	if all_rocks.size() > 0:
		await _multi(rock_mesh, rock_mat, all_rocks, 0.0, 0.0)


func _multi(mesh: Mesh, mat: Material, xforms: Array, begin: float, end: float) -> void:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = xforms.size()
	for i in range(xforms.size()):
		if (i & 63) == 0:
			await get_parent()._tick("scenery")
		mm.set_instance_transform(i, xforms[i])
	var inst := MultiMeshInstance3D.new()
	inst.multimesh = mm
	inst.material_override = mat
	inst.visibility_range_begin = begin
	inst.visibility_range_end = end
	# Shadows from the scenery would cost more than they show this far out.
	inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(inst)


func _atlas_material(cutout: bool) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_texture = atlas
	m.roughness = 0.9
	m.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	if cutout:
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		m.alpha_scissor_threshold = 0.5
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


# The atlas: bark, leaves, rock, and a tree seen from the side (the card),
# in a row of four tiles.
func _paint_atlas() -> ImageTexture:
	var img := Image.create(ATLAS * 4, ATLAS, false, Image.FORMAT_RGBA8)
	var grain := FastNoiseLite.new()
	grain.seed = 7
	grain.frequency = 0.05
	for y in range(ATLAS):
		await get_parent()._tick("scenery")
		for x in range(ATLAS):
			var g := 0.5 + 0.5 * grain.get_noise_2d(x * 0.4, y * 3.0)
			img.set_pixel(x, y, Color(0.30, 0.21, 0.13).lerp(Color(0.20, 0.14, 0.09), g))
			var l := 0.5 + 0.5 * grain.get_noise_2d(x + 300.0, y)
			img.set_pixel(ATLAS + x, y, Color(0.10, 0.24, 0.11).lerp(Color(0.20, 0.36, 0.16), l * l))
			var r := 0.5 + 0.5 * grain.get_noise_2d(x * 1.5 + 900.0, y * 1.5)
			img.set_pixel(2 * ATLAS + x, y, Color(0.36, 0.35, 0.33).lerp(Color(0.55, 0.53, 0.50), r))
			# The card: a trunk and a crown, transparent round them.
			var cx := absf(x - ATLAS * 0.5) / (ATLAS * 0.5)
			var up := 1.0 - float(y) / ATLAS
			var crown_w := clampf((1.0 - up) * 1.25, 0.0, 1.0) * (0.9 + 0.1 * l) if up > 0.12 else 0.0
			var c := Color(0, 0, 0, 0)
			if cx < crown_w:
				c = Color(0.10, 0.24, 0.11).lerp(Color(0.20, 0.36, 0.16), l * (1.0 - cx))
			elif up <= 0.16 and cx < 0.07:
				c = Color(0.27, 0.19, 0.12)
			img.set_pixel(3 * ATLAS + x, y, c)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


# A primitive's surface into `tool`, moved by `xf`, its UVs squeezed into
# atlas tile `tile` (0 to 3).
func _append(tool: SurfaceTool, prim: PrimitiveMesh, xf: Transform3D, tile: int) -> void:
	var arrays := prim.get_mesh_arrays()
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	for i in range(uvs.size()):
		uvs[i] = Vector2((tile + clampf(uvs[i].x, 0.02, 0.98)) / 4.0, clampf(uvs[i].y, 0.02, 0.98))
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	tool.append_from(m, 0, xf)


func _tree_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.18
	trunk.bottom_radius = 0.28
	trunk.height = 2.4
	trunk.radial_segments = 6
	trunk.rings = 1
	_append(tool, trunk, Transform3D(Basis.IDENTITY, Vector3(0, 1.2, 0)), 0)
	for part in [[3.2, 4.2, 3.6], [2.4, 3.6, 6.2], [1.4, 2.8, 8.4]]:
		var cone := CylinderMesh.new()
		cone.top_radius = 0.0
		cone.bottom_radius = part[0]
		cone.height = part[1]
		cone.radial_segments = 7
		cone.rings = 1
		_append(tool, cone, Transform3D(Basis.IDENTITY, Vector3(0, part[2], 0)), 1)
	tool.generate_normals()
	return tool.commit()


func _card_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var quad := QuadMesh.new()
	quad.size = Vector2(7.0, 10.0)
	for a in [0.0, PI * 0.5]:
		_append(tool, quad, Transform3D(Basis(Vector3.UP, a), Vector3(0, 5.0, 0)), 3)
	return tool.commit()


func _rock_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rock := SphereMesh.new()
	rock.radius = 0.5
	rock.height = 0.8
	rock.radial_segments = 6
	rock.rings = 3
	_append(tool, rock, Transform3D.IDENTITY, 2)
	tool.generate_normals()
	return tool.commit()
