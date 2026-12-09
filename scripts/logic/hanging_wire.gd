class_name HangingWire
extends Node3D

## Hanging rope wire with Verlet physics and a 1-voxel-texel (16 px/m)
## pixel spline rasterized onto an enclosing 3D plane.

const TEXELS_PER_METER: float = 16.0
const MAX_TEX_DIM: int = 256
const GRAVITY: float = 12.0
const SOLVER_ITERATIONS: int = 6
const SLEEP_EPSILON_SQ: float = 0.0000003
const SLEEP_TICKS_REQUIRED: int = 12
const HANGING_SHADER := preload("res://shaders/hanging_wire.gdshader")
const PERCH_SCRIPT := preload("res://scripts/world/wire_boid_perch.gd")

var wire_id: int = 0
var is_conductive: bool = true
var enable_boid_perch: bool = true
var anchor_a: Vector3 = Vector3.ZERO
var anchor_b: Vector3 = Vector3.ZERO

var body_a: RigidBody3D = null
var local_a: Vector3 = Vector3.ZERO
var body_b: RigidBody3D = null
var local_b: Vector3 = Vector3.ZERO

var has_cell_a: bool = false
var cell_a: Vector3i = Vector3i.ZERO
var face_a: int = -1
var u_a: int = 0
var v_a: int = 0

var has_cell_b: bool = false
var cell_b: Vector3i = Vector3i.ZERO
var face_b: int = -1
var u_b: int = 0
var v_b: int = 0

var slack: float = 1.12
var rope_length: float = 0.5
var segment_count: int = 12
var powered: bool = false

var _segment_len: float = 0.1
var _points: PackedVector3Array = PackedVector3Array()
var _prev_points: PackedVector3Array = PackedVector3Array()
var _asleep: bool = false
var _still_ticks: int = 0
var _wake_probe_tick: int = 0

var _mesh_instance: MeshInstance3D = null
var _mesh: ArrayMesh = null
var _material: ShaderMaterial = null
var _image: Image = null
var _texture: ImageTexture = null
var _tex_w: int = 0
var _tex_h: int = 0
var _perch_node: Node3D = null


func setup(a: Vector3, b: Vector3, slack_ratio: float = 1.12, segs: int = 12) -> void:
	anchor_a = a
	anchor_b = b
	slack = clampf(slack_ratio, 1.01, 2.0)
	segment_count = clampi(segs, 4, 32)

	var chord_len: float = maxf(anchor_a.distance_to(anchor_b), 0.1)
	rope_length = maxf(chord_len * slack, 0.15)
	_segment_len = rope_length / float(segment_count)

	_points.resize(segment_count + 1)
	_prev_points.resize(segment_count + 1)

	var sag_seed: float = maxf(rope_length - chord_len, 0.05) * 0.65
	for i in range(segment_count + 1):
		var t: float = float(i) / float(segment_count)
		var p: Vector3 = anchor_a.lerp(anchor_b, t)
		# Seed downward parabolic sag so the constraint solver settles smoothly.
		p.y -= sin(t * PI) * sag_seed
		_points[i] = p
		_prev_points[i] = p

	_ensure_visual_nodes()
	_ensure_perch_node(chord_len)
	set_powered(powered)
	wake()

	# Warm up solver for 4 steps so the initial frame looks natural.
	for _i in range(4):
		_solve_step(1.0 / 30.0)
	_asleep = false
	_still_ticks = 0
	_rebuild_plane_and_rasterize()


func set_body_attachments(
	a_body: RigidBody3D,
	a_local: Vector3,
	b_body: RigidBody3D,
	b_local: Vector3
) -> void:
	body_a = a_body
	local_a = a_local
	body_b = b_body
	local_b = b_local
	wake()


func set_anchors_metadata(meta_a: Dictionary, meta_b: Dictionary) -> void:
	has_cell_a = bool(meta_a.get("valid", false))
	if has_cell_a:
		cell_a = meta_a.get("cell", Vector3i.ZERO)
		face_a = int(meta_a.get("face", -1))
		u_a = int(meta_a.get("u", 0))
		v_a = int(meta_a.get("v", 0))
	else:
		face_a = -1

	has_cell_b = bool(meta_b.get("valid", false))
	if has_cell_b:
		cell_b = meta_b.get("cell", Vector3i.ZERO)
		face_b = int(meta_b.get("face", -1))
		u_b = int(meta_b.get("u", 0))
		v_b = int(meta_b.get("v", 0))
	else:
		face_b = -1


func set_powered(value: bool) -> void:
	powered = value
	if _material != null:
		_material.set_shader_parameter("powered", 1.0 if powered else 0.0)


func wake() -> void:
	_asleep = false
	_still_ticks = 0


func is_asleep() -> bool:
	return _asleep


func get_points() -> PackedVector3Array:
	return _points


func get_image() -> Image:
	return _image


func step_physics(delta: float) -> void:
	var dt: float = clampf(delta, 0.001, 0.05)

	if body_a != null and is_instance_valid(body_a):
		var new_a: Vector3 = body_a.to_global(local_a)
		if new_a.distance_squared_to(anchor_a) > 0.000001:
			anchor_a = new_a
			wake()
	if body_b != null and is_instance_valid(body_b):
		var new_b: Vector3 = body_b.to_global(local_b)
		if new_b.distance_squared_to(anchor_b) > 0.000001:
			anchor_b = new_b
			wake()

	_solve_rigid_body_constraint(dt)

	if _asleep:
		_wake_probe_tick = (_wake_probe_tick + 1) & 7
		if _wake_probe_tick == 0 and _probe_dynamic_collision():
			wake()
		else:
			return

	if _points.size() < 2:
		return

	var max_disp_sq: float = _solve_step(dt)

	if max_disp_sq < SLEEP_EPSILON_SQ:
		_still_ticks += 1
		if _still_ticks >= SLEEP_TICKS_REQUIRED:
			_asleep = true
	else:
		_still_ticks = 0

	_rebuild_plane_and_rasterize()


func _solve_rigid_body_constraint(dt: float) -> void:
	var has_a: bool = body_a != null and is_instance_valid(body_a) and not body_a.freeze
	var has_b: bool = body_b != null and is_instance_valid(body_b) and not body_b.freeze
	if not has_a and not has_b:
		return

	var diff: Vector3 = anchor_b - anchor_a
	var dist: float = diff.length()
	if dist <= rope_length or dist < 0.001:
		return

	var dir: Vector3 = diff / dist
	var stretch: float = dist - rope_length

	var r_a: Vector3 = (anchor_a - body_a.global_position) if has_a else Vector3.ZERO
	var r_b: Vector3 = (anchor_b - body_b.global_position) if has_b else Vector3.ZERO
	var vel_a: Vector3 = (body_a.linear_velocity + body_a.angular_velocity.cross(r_a)) if has_a else Vector3.ZERO
	var vel_b: Vector3 = (body_b.linear_velocity + body_b.angular_velocity.cross(r_b)) if has_b else Vector3.ZERO

	var rel_vel: float = (vel_b - vel_a).dot(dir)
	var inv_mass_a: float = (1.0 / maxf(body_a.mass, 0.1)) if has_a else 0.0
	var inv_mass_b: float = (1.0 / maxf(body_b.mass, 0.1)) if has_b else 0.0
	var inv_mass_sum: float = inv_mass_a + inv_mass_b
	if inv_mass_sum <= 0.0001:
		return

	var bias: float = (stretch / dt) * 0.28
	var impulse_mag: float = (rel_vel + bias) / inv_mass_sum
	if impulse_mag <= 0.0:
		return

	if has_a:
		body_a.apply_impulse(dir * impulse_mag, r_a)
	if has_b:
		body_b.apply_impulse(-dir * impulse_mag, r_b)


func _solve_step(dt: float) -> float:
	var n: int = _points.size()
	var gravity_step := Vector3(0.0, -GRAVITY * dt * dt, 0.0)
	var old_positions: PackedVector3Array = _points.duplicate()

	for i in range(1, n - 1):
		var cur: Vector3 = _points[i]
		var vel: Vector3 = (cur - _prev_points[i]) * 0.985
		_prev_points[i] = cur
		_points[i] = cur + vel + gravity_step

	_points[0] = anchor_a
	_points[n - 1] = anchor_b

	for _iter in range(SOLVER_ITERATIONS):
		_points[0] = anchor_a
		_points[n - 1] = anchor_b
		for i in range(n - 1):
			var p1: Vector3 = _points[i]
			var p2: Vector3 = _points[i + 1]
			var diff: Vector3 = p2 - p1
			var dist: float = diff.length()
			if dist < 0.00001:
				continue
			var err: float = (dist - _segment_len) / dist
			if i == 0:
				_points[i + 1] = p2 - diff * err
			elif i + 1 == n - 1:
				_points[i] = p1 + diff * err
			else:
				var half_corr: Vector3 = diff * (err * 0.5)
				_points[i] = p1 + half_corr
				_points[i + 1] = p2 - half_corr

	_collide_points_with_world(old_positions)

	var max_disp_sq: float = 0.0
	for i in range(1, n - 1):
		var d_sq: float = _points[i].distance_squared_to(old_positions[i])
		if d_sq > max_disp_sq:
			max_disp_sq = d_sq
	return max_disp_sq


func _collide_points_with_world(old_positions: PackedVector3Array) -> void:
	if not is_inside_tree():
		return
	var world := get_world_3d()
	if world == null:
		return
	var space_state := world.direct_space_state
	if space_state == null:
		return

	var n: int = _points.size()
	var rope_radius: float = 0.04
	var query := PhysicsRayQueryParameters3D.new()
	query.collision_mask = 1
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.hit_from_inside = false

	for i in range(1, n - 1):
		var cur: Vector3 = _points[i]
		var prev: Vector3 = old_positions[i]
		var delta_p: Vector3 = cur - prev
		var from_pt: Vector3 = prev + Vector3(0.0, rope_radius, 0.0)
		var to_pt: Vector3 = cur - Vector3(0.0, rope_radius, 0.0)
		if delta_p.length_squared() > 0.00001:
			from_pt = prev
			to_pt = cur + delta_p.normalized() * rope_radius
		if from_pt.distance_squared_to(to_pt) < 0.00001:
			continue

		var excl: Array[RID] = []
		if i == 1 and body_a != null and is_instance_valid(body_a):
			excl.append(body_a.get_rid())
		elif i == n - 2 and body_b != null and is_instance_valid(body_b):
			excl.append(body_b.get_rid())
		query.exclude = excl
		query.from = from_pt
		query.to = to_pt

		var hit: Dictionary = space_state.intersect_ray(query)
		if not hit.is_empty():
			var hit_pos: Vector3 = hit["position"]
			var hit_normal: Vector3 = (hit["normal"] as Vector3).normalized()
			var resolved: Vector3 = hit_pos + hit_normal * rope_radius
			_points[i] = resolved
			_prev_points[i] = resolved.lerp(_prev_points[i], 0.35)


func _probe_dynamic_collision() -> bool:
	if not is_inside_tree() or _points.size() < 3:
		return false
	var world := get_world_3d()
	if world == null or world.direct_space_state == null:
		return false
	var mid: Vector3 = _points[_points.size() >> 1]
	var query := PhysicsRayQueryParameters3D.create(
		mid + Vector3(0.0, 0.15, 0.0),
		mid - Vector3(0.0, 0.15, 0.0),
		1
	)
	var hit: Dictionary = world.direct_space_state.intersect_ray(query)
	if not hit.is_empty() and hit.get("collider") is RigidBody3D:
		return true
	return false


func _ensure_visual_nodes() -> void:
	if _mesh_instance != null and is_instance_valid(_mesh_instance):
		return
	_mesh = ArrayMesh.new()
	_material = ShaderMaterial.new()
	_material.shader = HANGING_SHADER
	if not is_conductive:
		_material.set_shader_parameter("off_color", Color(0.54, 0.41, 0.27))
		_material.set_shader_parameter("on_color", Color(0.54, 0.41, 0.27))
		_material.set_shader_parameter("powered", 0.0)
	else:
		_material.set_shader_parameter("powered", 1.0 if powered else 0.0)

	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "WirePlane"
	_mesh_instance.mesh = _mesh
	_mesh_instance.material_override = _material
	_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mesh_instance)


func _rebuild_plane_and_rasterize() -> void:
	_ensure_visual_nodes()
	if _points.is_empty():
		return

	var chord: Vector3 = anchor_b - anchor_a
	var horiz := Vector3(chord.x, 0.0, chord.z)
	var axis_x: Vector3 = horiz.normalized() if horiz.length_squared() > 0.0004 else Vector3.RIGHT
	var axis_y: Vector3 = Vector3.UP
	var normal: Vector3 = axis_x.cross(axis_y).normalized()

	var min_x: float = INF
	var max_x: float = -INF
	var min_y: float = INF
	var max_y: float = -INF

	var proj_x := PackedFloat32Array()
	var proj_y := PackedFloat32Array()
	proj_x.resize(_points.size())
	proj_y.resize(_points.size())

	for i in range(_points.size()):
		var rel: Vector3 = _points[i] - anchor_a
		var px: float = rel.dot(axis_x)
		var py: float = rel.dot(axis_y)
		proj_x[i] = px
		proj_y[i] = py
		if px < min_x: min_x = px
		if px > max_x: max_x = px
		if py < min_y: min_y = py
		if py > max_y: max_y = py

	var pad: float = 2.0 / TEXELS_PER_METER
	min_x -= pad
	max_x += pad
	min_y -= pad
	max_y += pad

	var raw_span_x: float = maxf(max_x - min_x, 0.25)
	var raw_span_y: float = maxf(max_y - min_y, 0.25)

	var new_w: int = clampi(int(ceil(raw_span_x * TEXELS_PER_METER)), 4, MAX_TEX_DIM)
	var new_h: int = clampi(int(ceil(raw_span_y * TEXELS_PER_METER)), 4, MAX_TEX_DIM)

	# Keep exact 1/16 m texel scale (clamped only if exceeding MAX_TEX_DIM).
	var scale_x: float = float(new_w - 1) / raw_span_x
	var scale_y: float = float(new_h - 1) / raw_span_y
	var px_per_meter_x: float = minf(TEXELS_PER_METER, scale_x)
	var px_per_meter_y: float = minf(TEXELS_PER_METER, scale_y)
	var world_w: float = float(new_w) / px_per_meter_x
	var world_h: float = float(new_h) / px_per_meter_y

	max_x = min_x + world_w
	min_y = max_y - world_h

	var size_changed: bool = (new_w != _tex_w or new_h != _tex_h or _image == null or _texture == null)
	if size_changed:
		_tex_w = new_w
		_tex_h = new_h
		_image = Image.create(_tex_w, _tex_h, false, Image.FORMAT_RGBA8)
	else:
		_image.fill(Color(0.0, 0.0, 0.0, 0.0))

	for i in range(_points.size() - 1):
		var x0: int = clampi(int(floor((proj_x[i] - min_x) * px_per_meter_x)), 0, _tex_w - 1)
		var y0: int = clampi(int(floor((max_y - proj_y[i]) * px_per_meter_y)), 0, _tex_h - 1)
		var x1: int = clampi(int(floor((proj_x[i + 1] - min_x) * px_per_meter_x)), 0, _tex_w - 1)
		var y1: int = clampi(int(floor((max_y - proj_y[i + 1]) * px_per_meter_y)), 0, _tex_h - 1)
		_rasterize_bresenham(x0, y0, x1, y1)

	if size_changed:
		_texture = ImageTexture.create_from_image(_image)
		_material.set_shader_parameter("wire_mask", _texture)
	else:
		_texture.update(_image)

	# Build plane quad in local coordinates (origin = anchor_a -> world anchor_a).
	global_position = anchor_a
	var tl: Vector3 = axis_x * min_x + axis_y * max_y
	var top_right: Vector3 = axis_x * max_x + axis_y * max_y
	var br: Vector3 = axis_x * max_x + axis_y * min_y
	var bl: Vector3 = axis_x * min_x + axis_y * min_y

	var verts := PackedVector3Array([tl, top_right, br, tl, br, bl])
	var normals := PackedVector3Array([normal, normal, normal, normal, normal, normal])
	var uvs := PackedVector2Array([
		Vector2(0.0, 0.0),
		Vector2(1.0, 0.0),
		Vector2(1.0, 1.0),
		Vector2(0.0, 0.0),
		Vector2(1.0, 1.0),
		Vector2(0.0, 1.0),
	])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs

	_mesh.clear_surfaces()
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	if _perch_node != null and is_instance_valid(_perch_node) and _points.size() >= 2:
		_perch_node.global_position = _points[_points.size() >> 1]


func _ensure_perch_node(chord_len: float) -> void:
	if not enable_boid_perch:
		return
	if _perch_node != null and is_instance_valid(_perch_node):
		return
	_perch_node = PERCH_SCRIPT.new()
	_perch_node.name = "WireBoidPerch"
	_perch_node.call("set_capacity", clampi(int(floor(chord_len * 1.5)), 2, 10))
	add_child(_perch_node)


func _rasterize_bresenham(x0: int, y0: int, x1: int, y1: int) -> void:
	var dx: int = absi(x1 - x0)
	var dy: int = -absi(y1 - y0)
	var sx: int = 1 if x0 < x1 else -1
	var sy: int = 1 if y0 < y1 else -1
	var err: int = dx + dy
	var x: int = x0
	var y: int = y0

	while true:
		var shade: float = 0.85 if ((x + y) & 1) == 0 else 1.0
		_image.set_pixel(x, y, Color(shade, shade, shade, 1.0))
		if x == x1 and y == y1:
			break
		var e2: int = 2 * err
		if e2 >= dy:
			err += dy
			x += sx
		if e2 <= dx:
			err += dx
			y += sy


## Computes minimum distance from a ray to this hanging wire's polyline.
func distance_to_ray(origin: Vector3, direction: Vector3) -> float:
	if _points.size() < 2:
		return INF
	var ray_dir: Vector3 = direction.normalized()
	var best: float = INF
	for i in range(_points.size() - 1):
		var d: float = _ray_segment_distance(origin, ray_dir, _points[i], _points[i + 1])
		if d < best:
			best = d
	return best


static func _ray_segment_distance(ro: Vector3, rd: Vector3, a: Vector3, b: Vector3) -> float:
	var seg: Vector3 = b - a
	var seg_len_sq: float = seg.length_squared()
	if seg_len_sq < 0.00001:
		var v: Vector3 = a - ro
		var t_pt: float = maxf(v.dot(rd), 0.0)
		return (ro + rd * t_pt).distance_to(a)

	# Closest points between ray (ro + s*rd, s>=0) and segment (a + t*seg, 0<=t<=1)
	var w0: Vector3 = ro - a
	var a_dot: float = rd.dot(rd)
	var b_dot: float = rd.dot(seg)
	var c_dot: float = seg_len_sq
	var d_dot: float = rd.dot(w0)
	var e_dot: float = seg.dot(w0)
	var denom: float = a_dot * c_dot - b_dot * b_dot

	var sc: float
	var tc: float
	if denom < 0.00001:
		sc = 0.0
		tc = clampf(e_dot / c_dot, 0.0, 1.0)
	else:
		sc = (b_dot * e_dot - c_dot * d_dot) / denom
		tc = (a_dot * e_dot - b_dot * d_dot) / denom
		if sc < 0.0:
			sc = 0.0
			tc = clampf(e_dot / c_dot, 0.0, 1.0)
		elif tc < 0.0:
			tc = 0.0
			sc = maxf(-d_dot / a_dot, 0.0)
		elif tc > 1.0:
			tc = 1.0
			sc = maxf((b_dot - d_dot) / a_dot, 0.0)

	var p_ray: Vector3 = ro + rd * sc
	var p_seg: Vector3 = a + seg * tc
	return p_ray.distance_to(p_seg)


func to_dict() -> Dictionary:
	return {
		"a": [anchor_a.x, anchor_a.y, anchor_a.z],
		"b": [anchor_b.x, anchor_b.y, anchor_b.z],
		"slack": slack,
		"segments": segment_count,
		"is_conductive": is_conductive,
		"enable_boid_perch": enable_boid_perch,
		"has_cell_a": has_cell_a,
		"cell_a": [cell_a.x, cell_a.y, cell_a.z],
		"face_a": face_a,
		"u_a": u_a,
		"v_a": v_a,
		"has_cell_b": has_cell_b,
		"cell_b": [cell_b.x, cell_b.y, cell_b.z],
		"face_b": face_b,
		"u_b": u_b,
		"v_b": v_b,
	}


static func from_dict(d: Dictionary) -> Node3D:
	var script_res: GDScript = load("res://scripts/logic/hanging_wire.gd")
	var hw: Node3D = script_res.new()
	var a_arr: Array = d.get("a", [0.0, 0.0, 0.0])
	var b_arr: Array = d.get("b", [0.0, 0.0, 0.0])
	var a := Vector3(float(a_arr[0]), float(a_arr[1]), float(a_arr[2]))
	var b := Vector3(float(b_arr[0]), float(b_arr[1]), float(b_arr[2]))
	var slack_val: float = float(d.get("slack", 1.12))
	var segs: int = int(d.get("segments", 12))
	hw.is_conductive = bool(d.get("is_conductive", true))
	hw.enable_boid_perch = bool(d.get("enable_boid_perch", hw.is_conductive))

	hw.has_cell_a = bool(d.get("has_cell_a", false))
	if hw.has_cell_a:
		var ca: Array = d.get("cell_a", [0, 0, 0])
		hw.cell_a = Vector3i(int(ca[0]), int(ca[1]), int(ca[2]))
		hw.face_a = int(d.get("face_a", -1))
		hw.u_a = int(d.get("u_a", 0))
		hw.v_a = int(d.get("v_a", 0))

	hw.has_cell_b = bool(d.get("has_cell_b", false))
	if hw.has_cell_b:
		var cb: Array = d.get("cell_b", [0, 0, 0])
		hw.cell_b = Vector3i(int(cb[0]), int(cb[1]), int(cb[2]))
		hw.face_b = int(d.get("face_b", -1))
		hw.u_b = int(d.get("u_b", 0))
		hw.v_b = int(d.get("v_b", 0))

	hw.setup(a, b, slack_val, segs)
	return hw
