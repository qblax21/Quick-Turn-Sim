# SPDX-License-Identifier: Apache-2.0
# Near-track detail (D-181), for the view from the seat: the ground as one
# mesh over the relief the core shaped (mounds beyond the barriers), with
# the verge varied (dry and lush patches, worn edges along the road), short
# grass tufts on the verge, tyre walls along the barriers in the corners,
# a marshal post behind each corner and advertising boards along the
# straights. All of it is drawn only: the relief is the core's ground, and
# the tyre walls stand on the barriers the core already makes solid. Built
# from the track at start-up; no assets loaded. `--no-trackside` leaves it
# out, for measuring what it costs; --ts-skip=ground,tufts,barrier, parts.
extends Node3D

# The ground mesh is drawn this far below the core's heights, so the road
# and the regions laid on the level ground stay on top of it.
const DROP := 0.012
const TUFT_CHUNK_M := 64.0
const TUFT_RANGE_M := 70.0
const TYRE_RANGE_M := 260.0
# Barrier pieces this close to a corner (by the radius of the nearest part
# of the path) get tyres; the rest get boards.
const TYRE_RADIUS_M := 90.0
# Fictional advertisers: name, panel colour, text colour.
const BRANDS := [
	["KESTREL OILS", Color(0.10, 0.20, 0.45), Color(0.98, 0.85, 0.20)],
	["HARROW TYRE CO.", Color(0.95, 0.95, 0.93), Color(0.10, 0.10, 0.12)],
	["QUICK TURN", Color(0.75, 0.10, 0.10), Color(0.98, 0.98, 0.98)],
	["TERNWAY FUEL", Color(0.98, 0.78, 0.10), Color(0.12, 0.12, 0.14)],
	["NORTHFIELD BRAKES", Color(0.12, 0.12, 0.14), Color(0.95, 0.30, 0.10)],
	["BRACKEN COFFEE", Color(0.30, 0.18, 0.10), Color(0.96, 0.92, 0.84)],
	["GALLOWAY GEARS", Color(0.10, 0.45, 0.25), Color(0.98, 0.98, 0.98)],
]

var world
var sim
# The paths sampled every SAMPLE_M: position and 1/radius (signed, left +).
const SAMPLE_M := 4.0
var samples := PackedVector3Array()
var bends := PackedFloat32Array()


static func wanted() -> bool:
	return not "--no-trackside" in OS.get_cmdline_user_args()


func build(owner_world, paths: Dictionary, info: Dictionary) -> void:
	world = owner_world
	sim = world.sim_ref
	for path in paths.values():
		var pts: PackedVector3Array = world._sample_path(path, SAMPLE_M)
		var n := pts.size()
		await world._tick("trackside paths")
		for i in range(n):
			var before: Vector3 = pts[i] - pts[maxi(i - 1, 0)]
			var after: Vector3 = pts[mini(i + 1, n - 1)] - pts[i]
			var a := Vector2(before.x, before.z)
			var b := Vector2(after.x, after.z)
			samples.append(pts[i])
			bends.append(a.angle_to(b) / SAMPLE_M if a.length() > 0.5 and b.length() > 0.5 else 0.0)
	# --ts-skip=ground,tufts,barrier leaves parts out, for measuring them.
	var skip := ""
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--ts-skip="):
			skip = arg
	await world._pace("trackside paths")
	var grid: Dictionary = sim.relief_grid()
	if not grid.is_empty() and not info.get("has_terrain", false):
		if not "ground" in skip: await _build_ground(grid, info)
		await world._pace("trackside ground")
		if not "tufts" in skip: await _build_tufts(grid, info)
		await world._pace("trackside tufts")
	if not "barrier" in skip: await _build_barrier_dressing()
	await world._pace("trackside barriers")


# Index of the nearest sample to a point.
func _nearest(p: Vector3) -> int:
	var best := 0
	var best_d := INF
	for i in range(samples.size()):
		var d := Vector2(samples[i].x - p.x, samples[i].z - p.z).length_squared()
		if d < best_d:
			best_d = d
			best = i
	return best


# One mesh over the whole drawn square, from the relief grid, coloured
# with patches and worn edges; it replaces the level ground plane.
func _build_ground(grid: Dictionary, info: Dictionary) -> void:
	var cells: int = grid.cells
	var cell: float = grid.cell
	var origin: float = grid.origin
	var height: PackedFloat32Array = grid.height
	var distance: PackedFloat32Array = grid.distance
	var base: Color = world._surface_color(info.get("default_surface", "grass"))
	var patches := FastNoiseLite.new()
	patches.seed = 41
	patches.frequency = 0.012
	var fine := FastNoiseLite.new()
	fine.seed = 43
	fine.frequency = 0.09
	var top: float = 0.01
	for h in height:
		top = maxf(top, h)
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	vertices.resize(cells * cells)
	normals.resize(cells * cells)
	colors.resize(cells * cells)
	for i in range(cells):
		await world._tick("trackside ground")
		for j in range(cells):
			var k := i * cells + j
			# Simulation (x, y) is Godot (-z, -x).
			var sx := origin + i * cell
			var sy := origin + j * cell
			var h: float = height[k]
			vertices[k] = Vector3(-sy, h - DROP, -sx)
			var hx: float = height[mini(i + 1, cells - 1) * cells + j] - height[maxi(i - 1, 0) * cells + j]
			var hy: float = height[i * cells + mini(j + 1, cells - 1)] - height[i * cells + maxi(j - 1, 0)]
			# d/dGodot-x = -d/dy and d/dGodot-z = -d/dx.
			normals[k] = Vector3(hy / (2.0 * cell), 1.0, hx / (2.0 * cell)).normalized()
			colors[k] = _verge_color(base, distance[k], h / top, patches.get_noise_2d(sx, sy), fine.get_noise_2d(sx, sy))
	var indices := PackedInt32Array()
	indices.resize((cells - 1) * (cells - 1) * 6)
	var w := 0
	for i in range(cells - 1):
		await world._tick("trackside")
		for j in range(cells - 1):
			var a := i * cells + j
			indices[w] = a
			indices[w + 1] = a + 1
			indices[w + 2] = a + cells
			indices[w + 3] = a + 1
			indices[w + 4] = a + cells + 1
			indices[w + 5] = a + cells
			w += 6
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = world._ground_material(Color(1, 1, 1), "grass", true)
	add_child(instance)


# Grass colour at `d` metres from the nearest centre line, `t` of the way
# up the highest mound, with broad patches `patch` and fine `grain` noise.
func _verge_color(base: Color, d: float, t: float, patch: float, grain: float) -> Color:
	var c := base
	# Dry, pale patches and dark, lush ones.
	c = c.lerp(Color(0.46, 0.48, 0.25), clampf(patch * 1.6, 0.0, 0.55))
	c = c.lerp(Color(0.18, 0.34, 0.12), clampf(-patch * 1.6, 0.0, 0.45))
	# Higher ground drier.
	c = c.lerp(Color(0.48, 0.50, 0.32), t * 0.35)
	# Worn to earth along the road edge, where wheels drop off: in a band a
	# few metres wide, broken up.
	var edge := clampf(1.0 - absf(d - 8.5) / 2.5, 0.0, 1.0) * clampf(grain * 2.0 + 0.3, 0.0, 1.0)
	c = c.lerp(Color(0.36, 0.30, 0.21), edge * 0.7)
	return c


# A few blades of grass in a low clump: thin triangles round a centre.
func _tuft_mesh() -> ArrayMesh:
	var vertices := PackedVector3Array()
	var colors := PackedColorArray()
	var blades := 5
	for b in range(blades):
		var angle := TAU * b / blades + 0.4 * b
		var dir := Vector3(cos(angle), 0.0, sin(angle))
		var side := Vector3(-dir.z, 0.0, dir.x) * 0.025
		var root := dir * 0.03
		var tip := dir * 0.12 + Vector3.UP * (0.16 + 0.05 * (b % 3))
		vertices.append_array(PackedVector3Array([root - side, root + side, tip]))
		var dark := Color(0.16, 0.30, 0.10)
		colors.append_array(PackedColorArray([dark, dark, Color(0.42, 0.52, 0.24)]))
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_COLOR] = colors
	var tool := SurfaceTool.new()
	tool.create_from_arrays(arrays, Mesh.PRIMITIVE_TRIANGLES)
	tool.generate_normals()
	var mesh := tool.commit()
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	material.vertex_color_is_srgb = true
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.roughness = 0.95
	mesh.surface_set_material(0, material)
	return mesh


# Tufts on the grass between the road and the barriers, in square chunks
# drawn only within TUFT_RANGE_M of the camera.
func _build_tufts(grid: Dictionary, info: Dictionary) -> void:
	var grass := -1
	var ids: Array = info.get("surface_ids", [])
	for k in range(ids.size()):
		if (k & 63) == 0:
			await world._tick("trackside")
		if ids[k] == "grass":
			grass = k
	if grass < 0:
		return
	var cells: int = grid.cells
	var cell: float = grid.cell
	var origin: float = grid.origin
	var distance: PackedFloat32Array = grid.distance
	var height: PackedFloat32Array = grid.height
	var rng := RandomNumberGenerator.new()
	rng.seed = 181
	var spots := PackedVector3Array()
	for i in range(cells - 1):
		await world._tick("trackside")
		for j in range(cells - 1):
			var d: float = distance[i * cells + j]
			if d < 8.0 or d > 36.0:
				continue
			# Thicker away from the road edge.
			var count := 3 if d < 12.0 else 6
			for t in range(count):
				var sx := origin + (i + rng.randf()) * cell
				var sy := origin + (j + rng.randf()) * cell
				spots.append(Vector3(-sy, float(height[i * cells + j]), -sx))
	if spots.is_empty():
		return
	# In chunks with a tick between (D-195): one call took 70 ms on Harrow.
	# Each spot's surface is its own, so the result is the same.
	var surfaces := PackedInt32Array()
	var at := 0
	while at < spots.size():
		var part: PackedInt32Array = sim.surface_indices(spots.slice(at, at + 1024))
		surfaces.append_array(part)
		at += 1024
		await world._tick("trackside surfaces")
	var chunks := {}
	for k in range(spots.size()):
		if (k & 63) == 0:
			await world._tick("trackside tufts")
		if surfaces[k] != grass:
			continue
		var p := spots[k]
		var key := Vector2i(floori(p.x / TUFT_CHUNK_M), floori(p.z / TUFT_CHUNK_M))
		if not chunks.has(key):
			chunks[key] = []
		chunks[key].append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * rng.randf_range(0.7, 1.4)), p))
	var mesh := _tuft_mesh()
	for key in chunks:
		await _chunk(mesh, chunks[key], TUFT_RANGE_M)


# One MultiMesh of `xforms`, drawn within `range_m` of the camera.
func _chunk(mesh: Mesh, xforms: Array, range_m: float) -> void:
	var multi := MultiMesh.new()
	multi.transform_format = MultiMesh.TRANSFORM_3D
	multi.mesh = mesh
	multi.instance_count = xforms.size()
	for k in range(xforms.size()):
		if (k & 255) == 0:
			await world._tick("trackside chunk")
		multi.set_instance_transform(k, xforms[k])
	var instance := MultiMeshInstance3D.new()
	instance.multimesh = multi
	instance.visibility_range_end = range_m
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(instance)


func _tyre_mesh(color: Color) -> ArrayMesh:
	var tyre := CylinderMesh.new()
	tyre.top_radius = 0.28
	tyre.bottom_radius = 0.28
	tyre.height = 0.2
	tyre.radial_segments = 8
	tyre.rings = 1
	var mesh := ArrayMesh.new()
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	tool.append_from(tyre, 0, Transform3D.IDENTITY)
	tool.commit(mesh)
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.85
	mesh.surface_set_material(0, material)
	return mesh


# Tyres stacked four high along the barriers in the corners, a marshal post
# behind each corner's barrier, boards along the straights.
func _build_barrier_dressing() -> void:
	var ends: PackedVector3Array = sim.track_walls()
	if ends.is_empty():
		return
	var tyre_chunks := {}
	var white_chunks := {}
	var stack := 0
	var corner_runs: Array = []
	var run: Array = []
	var board_gap := 0.0
	var brand := 0
	var rng := RandomNumberGenerator.new()
	rng.seed = 182
	for i in range(0, ends.size() - 1, 2):
		if (i & 63) == 0:
			await world._tick("trackside barriers")
		var a := ends[i]
		var b := ends[i + 1]
		var length := a.distance_to(b)
		if length < 0.05:
			continue
		var mid := (a + b) * 0.5
		var near := _nearest(mid)
		var bend := absf(bends[near])
		var outward := Vector3(mid.x - samples[near].x, 0.0, mid.z - samples[near].z).normalized()
		if bend > 1.0 / TYRE_RADIUS_M:
			# The tyres stand in for the drawn barrier here (as thick as the
			# solid one), so world.gd leaves this piece out.
			world.tyre_pieces[i] = true
			run.append([mid, outward, near])
			var along := (b - a) / length
			var steps := int(length / 0.56)
			for s in range(steps):
				var base := a + along * (0.28 + s * 0.56)
				# Every few stacks painted white, as tyre walls often are.
				var target: Dictionary = white_chunks if (stack / 3) % 4 == 0 else tyre_chunks
				stack += 1
				for level in range(4):
					var p := base + Vector3(0.0, 0.1 + level * 0.2, 0.0)
					var key := Vector2i(floori(p.x / TUFT_CHUNK_M), floori(p.z / TUFT_CHUNK_M))
					if not target.has(key):
						target[key] = []
					target[key].append(Transform3D(Basis(Vector3.UP, rng.randf() * TAU), p))
			continue
		if not run.is_empty():
			corner_runs.append(run)
			run = []
		board_gap -= length
		if board_gap <= 0.0:
			_hoarding(mid, outward, BRANDS[brand % BRANDS.size()])
			brand += 1
			board_gap = 26.0
	if not run.is_empty():
		corner_runs.append(run)
	var mesh := _tyre_mesh(Color(0.07, 0.07, 0.075))
	for key in tyre_chunks:
		await world._tick("trackside tyres")
		await _chunk(mesh, tyre_chunks[key], TYRE_RANGE_M)
	var white := _tyre_mesh(Color(0.85, 0.85, 0.83))
	for key in white_chunks:
		await world._tick("trackside tyres")
		await _chunk(white, white_chunks[key], TYRE_RANGE_M)
	# Posts numbered in the order the corners come along the path.
	corner_runs.sort_custom(func(x, y): return x[0][2] < y[0][2])
	var number := 1
	for r in corner_runs:
		if r.size() < 4:
			continue
		await world._tick("trackside posts")
		var middle: Array = r[r.size() / 2]
		_marshal_post(middle[0] + middle[1] * 2.6, middle[1], number)
		number += 1


# An advertising board on two posts just behind the barrier, facing the road.
func _hoarding(at: Vector3, outward: Vector3, brand: Array) -> void:
	var node := Node3D.new()
	add_child(node)
	node.position = at + outward * 0.45
	# +Z of the node faces the road.
	node.basis = Basis.looking_at(outward, Vector3.UP)
	var panel := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(6.0, 1.0, 0.06)
	panel.mesh = mesh
	panel.material_override = world._material(brand[1])
	panel.position.y = 1.35
	node.add_child(panel)
	for side in [-2.6, 2.6]:
		var post := MeshInstance3D.new()
		var post_mesh := BoxMesh.new()
		post_mesh.size = Vector3(0.08, 1.85, 0.08)
		post.mesh = post_mesh
		post.material_override = world._material(Color(0.35, 0.36, 0.38))
		post.position = Vector3(side, 0.92, -0.07)
		node.add_child(post)
	var label := Label3D.new()
	label.text = brand[0]
	label.font_size = 160
	label.pixel_size = 0.004
	label.outline_size = 0
	label.modulate = brand[2]
	label.position = Vector3(0.0, 1.35, 0.035)
	label.visibility_range_end = 220.0
	node.add_child(label)


# A marshal post: a small white hut on a concrete base, an orange board
# with the post's number facing the road, and a pole with a flag.
func _marshal_post(at: Vector3, outward: Vector3, number: int) -> void:
	var ground: Vector3 = sim.ground_heights(PackedVector3Array([at]))[0]
	var node := Node3D.new()
	add_child(node)
	node.position = Vector3(at.x, ground.y, at.z)
	node.basis = Basis.looking_at(outward, Vector3.UP)
	var parts := [
		[Vector3(2.4, 0.25, 2.0), Vector3(0.0, 0.12, 0.0), Color(0.62, 0.62, 0.60)],
		[Vector3(1.8, 2.1, 1.5), Vector3(0.0, 1.3, -0.1), Color(0.92, 0.92, 0.90)],
		[Vector3(2.1, 0.12, 1.8), Vector3(0.0, 2.41, -0.1), Color(0.25, 0.27, 0.30)],
		[Vector3(1.2, 0.5, 0.06), Vector3(0.0, 1.75, 0.68), Color(0.95, 0.45, 0.08)],
		[Vector3(0.06, 3.4, 0.06), Vector3(1.0, 1.7, 0.75), Color(0.75, 0.75, 0.75)],
		[Vector3(0.7, 0.45, 0.02), Vector3(1.38, 3.15, 0.75), Color(0.98, 0.85, 0.10)],
	]
	for part in parts:
		var box := MeshInstance3D.new()
		var mesh := BoxMesh.new()
		mesh.size = part[0]
		box.mesh = mesh
		box.position = part[1]
		box.material_override = world._material(part[2])
		node.add_child(box)
	var label := Label3D.new()
	label.text = str(number)
	label.font_size = 120
	label.pixel_size = 0.004
	label.outline_size = 0
	label.modulate = Color(0.05, 0.05, 0.05)
	label.position = Vector3(0.0, 1.75, 0.72)
	label.visibility_range_end = 220.0
	node.add_child(label)
