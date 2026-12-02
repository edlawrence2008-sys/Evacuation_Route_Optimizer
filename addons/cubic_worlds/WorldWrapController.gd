class_name WorldWrapController
extends Node

## Runtime seamless circumnavigation controller for upright worlds:
## - `torus`: wraps Player and NPCs across East<->West and North<->South bounds.
## - `upright_cube`: seamlessly teleports Player and NPCs across all 24 directed
##   edges of the 6 upright cube faces with exact 90/180/270 deg yaw & velocity
##   rotation while keeping standard -Y gravity everywhere.
##
## To eliminate visual pop-in and fall-through on crossing, this controller:
## 1. Registers destination seam chunks as secondary preload anchors on
##    ChunkStreamer/ChunkMesher when the player approaches within `preload_margin`.
## 2. Gates player crossing on destination chunk collision readiness while the
##    player walks on the real periodic/seam-skirt terrain past the nominal seam.

const UPRIGHT_CUBE_GEN = preload("res://addons/cubic_worlds/UprightCubeGenerator.gd")

const SEAM_HYSTERESIS: float = 0.5
const PRELOAD_MARGIN: float = 64.0
const PRELOAD_RADIUS_CHUNKS: int = 5

var config: Dictionary = {}
var active: bool = false
var _last_preload_chunk: Vector2i = Vector2i(2147483647, 2147483647)


func _ready() -> void:
	add_to_group("world_wrap_controller")


func _exit_tree() -> void:
	_clear_secondary_anchors()


func configure(wrap_config: Dictionary) -> void:
	config = wrap_config.duplicate(true)
	var mode: String = String(config.get("mode", ""))
	active = (mode == "torus" or mode == "upright_cube")
	_last_preload_chunk = Vector2i(2147483647, 2147483647)
	set_physics_process(active)
	if not active:
		_clear_secondary_anchors()


func _clear_secondary_anchors() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var streamer := tree.get_first_node_in_group("chunk_streamer")
	if streamer != null and streamer.has_method("set_secondary_anchors"):
		var empty: Array[Vector2i] = []
		streamer.call("set_secondary_anchors", empty, 0)


func _physics_process(_delta: float) -> void:
	if not active:
		return
	var tree := get_tree()
	if tree == null:
		return

	var grid := tree.get_first_node_in_group("grid_map")
	var streamer := tree.get_first_node_in_group("chunk_streamer")
	var player := tree.get_first_node_in_group("Player") as Node3D
	if player != null and is_instance_valid(player):
		_update_preload_anchors(player, streamer, grid)
		if _wrap_entity(player, grid, true):
			_last_preload_chunk = Vector2i(2147483647, 2147483647)
			if streamer != null and streamer.has_method("refresh_streaming"):
				streamer.call("refresh_streaming")
			_update_preload_anchors(player, streamer, grid)

	for npc_node in tree.get_nodes_in_group("npc"):
		var npc := npc_node as Node3D
		if npc != null and is_instance_valid(npc) and npc.visible:
			_wrap_entity(npc, grid, false)


func _world_pos_to_chunk(pos: Vector3, grid) -> Vector2i:
	if grid != null and grid.has_method("position_to_chunk"):
		return grid.position_to_chunk(pos)
	return Vector2i(floori(pos.x / 16.0), floori(pos.z / 16.0))


func _is_destination_ready(dest_pos: Vector3, grid, entity: Node3D, is_player: bool) -> bool:
	if not is_player or grid == null:
		return true
	if entity != null and entity.get("noclip") == true:
		return true
	if not grid.has_method("get_mesher"):
		return true
	var mesher = grid.get_mesher()
	if mesher == null or not mesher.has_method("has_chunk_collision"):
		return true
	var dest_chunk: Vector2i = _world_pos_to_chunk(dest_pos, grid)
	return bool(mesher.has_chunk_collision(dest_chunk))


func compute_preload_anchors(pos: Vector3, grid = null) -> Array[Vector2i]:
	var anchors: Array[Vector2i] = []
	var mode: String = String(config.get("mode", ""))

	if mode == "torus":
		var min_x: float = float(config.get("min_x", -128.0))
		var max_x: float = float(config.get("max_x", 128.0))
		var min_z: float = float(config.get("min_z", -128.0))
		var max_z: float = float(config.get("max_z", 128.0))
		var width: float = max_x - min_x
		var depth: float = max_z - min_z
		var do_x: bool = bool(config.get("wrap_x", true)) and width > 1.0
		var do_z: bool = bool(config.get("wrap_z", true)) and depth > 1.0

		var dx_shift: float = 0.0
		if do_x:
			if pos.x >= max_x - PRELOAD_MARGIN:
				dx_shift = -width
			elif pos.x <= min_x + PRELOAD_MARGIN:
				dx_shift = width

		var dz_shift: float = 0.0
		if do_z:
			if pos.z >= max_z - PRELOAD_MARGIN:
				dz_shift = -depth
			elif pos.z <= min_z + PRELOAD_MARGIN:
				dz_shift = depth

		if absf(dx_shift) > 0.5:
			anchors.append(_world_pos_to_chunk(Vector3(pos.x + dx_shift, pos.y, pos.z), grid))
		if absf(dz_shift) > 0.5:
			anchors.append(_world_pos_to_chunk(Vector3(pos.x, pos.y, pos.z + dz_shift), grid))
		if absf(dx_shift) > 0.5 and absf(dz_shift) > 0.5:
			anchors.append(_world_pos_to_chunk(Vector3(pos.x + dx_shift, pos.y, pos.z + dz_shift), grid))

	elif mode == "upright_cube":
		var half_size: float = float(config.get("half_size", 64.0))
		var face_stride: float = float(config.get("face_stride", 384.0))
		if half_size <= 1.0 or face_stride <= 1.0:
			return anchors
		var face_idx: int = clampi(int(round(pos.x / face_stride)), 0, UPRIGHT_CUBE_GEN.FACE_COUNT - 1)
		var u: float = pos.x - float(face_idx) * face_stride
		var v: float = pos.z

		if u >= half_size - PRELOAD_MARGIN:
			var c_pos := UPRIGHT_CUBE_GEN.cross_face_edge(face_idx, maxf(u, half_size + 1.0), v, half_size, face_stride, Vector3.ZERO)
			if not c_pos.is_empty():
				anchors.append(_world_pos_to_chunk(Vector3(float(c_pos["world_x"]), pos.y, float(c_pos["world_z"])), grid))
		elif u <= -half_size + PRELOAD_MARGIN:
			var c_neg := UPRIGHT_CUBE_GEN.cross_face_edge(face_idx, minf(u, -half_size - 1.0), v, half_size, face_stride, Vector3.ZERO)
			if not c_neg.is_empty():
				anchors.append(_world_pos_to_chunk(Vector3(float(c_neg["world_x"]), pos.y, float(c_neg["world_z"])), grid))

		if v >= half_size - PRELOAD_MARGIN:
			var c_vpos := UPRIGHT_CUBE_GEN.cross_face_edge(face_idx, u, maxf(v, half_size + 1.0), half_size, face_stride, Vector3.ZERO)
			if not c_vpos.is_empty():
				var ch := _world_pos_to_chunk(Vector3(float(c_vpos["world_x"]), pos.y, float(c_vpos["world_z"])), grid)
				if not anchors.has(ch):
					anchors.append(ch)
		elif v <= -half_size + PRELOAD_MARGIN:
			var c_vneg := UPRIGHT_CUBE_GEN.cross_face_edge(face_idx, u, minf(v, -half_size - 1.0), half_size, face_stride, Vector3.ZERO)
			if not c_vneg.is_empty():
				var ch := _world_pos_to_chunk(Vector3(float(c_vneg["world_x"]), pos.y, float(c_vneg["world_z"])), grid)
				if not anchors.has(ch):
					anchors.append(ch)

	return anchors


func _update_preload_anchors(player: Node3D, streamer, grid) -> void:
	if streamer == null or not streamer.has_method("set_secondary_anchors"):
		return
	var cur_chunk: Vector2i = _world_pos_to_chunk(player.global_position, grid)
	if cur_chunk == _last_preload_chunk:
		return
	_last_preload_chunk = cur_chunk
	var anchors: Array[Vector2i] = compute_preload_anchors(player.global_position, grid)
	streamer.call("set_secondary_anchors", anchors, PRELOAD_RADIUS_CHUNKS)


func _wrap_entity(entity: Node3D, grid = null, is_player: bool = false) -> bool:
	var mode: String = String(config.get("mode", ""))
	if mode == "torus":
		return _wrap_torus(entity, grid, is_player)
	elif mode == "upright_cube":
		return _wrap_upright_cube(entity, grid, is_player)
	return false


func _wrap_torus(entity: Node3D, grid, is_player: bool) -> bool:
	var pos: Vector3 = entity.global_position
	var min_x: float = float(config.get("min_x", -128.0))
	var max_x: float = float(config.get("max_x", 128.0))
	var min_z: float = float(config.get("min_z", -128.0))
	var max_z: float = float(config.get("max_z", 128.0))
	var width: float = max_x - min_x
	var depth: float = max_z - min_z
	var do_x: bool = bool(config.get("wrap_x", true)) and width > 1.0
	var do_z: bool = bool(config.get("wrap_z", true)) and depth > 1.0
	var dest: Vector3 = pos
	var moved: bool = false
	var overshoot: float = 0.0

	if do_x:
		if pos.x >= max_x + SEAM_HYSTERESIS:
			dest.x -= width
			overshoot = maxf(overshoot, pos.x - max_x)
			moved = true
		elif pos.x < min_x - SEAM_HYSTERESIS:
			dest.x += width
			overshoot = maxf(overshoot, min_x - pos.x)
			moved = true

	if do_z:
		if pos.z >= max_z + SEAM_HYSTERESIS:
			dest.z -= depth
			overshoot = maxf(overshoot, pos.z - max_z)
			moved = true
		elif pos.z < min_z - SEAM_HYSTERESIS:
			dest.z += depth
			overshoot = maxf(overshoot, min_z - pos.z)
			moved = true

	if not moved:
		return false

	# Wait briefly on real periodic terrain if destination collision is still building.
	if is_player and overshoot < PRELOAD_MARGIN * 0.75 and not _is_destination_ready(dest, grid, entity, true):
		return false

	entity.global_position = dest
	return true


func _wrap_upright_cube(entity: Node3D, grid, is_player: bool) -> bool:
	var half_size: float = float(config.get("half_size", 64.0))
	var face_stride: float = float(config.get("face_stride", 384.0))
	var seam_padding: float = float(config.get("seam_padding", 64.0))
	if half_size <= 1.0 or face_stride <= 1.0:
		return false

	var pos: Vector3 = entity.global_position
	var face_idx: int = clampi(int(round(pos.x / face_stride)), 0, UPRIGHT_CUBE_GEN.FACE_COUNT - 1)
	var u: float = pos.x - float(face_idx) * face_stride
	var v: float = pos.z

	var limit: float = half_size + SEAM_HYSTERESIS
	if absf(u) <= limit and absf(v) <= limit:
		return false

	var vel: Vector3 = Vector3.ZERO
	if entity is CharacterBody3D:
		vel = (entity as CharacterBody3D).velocity

	var crossed: Dictionary = UPRIGHT_CUBE_GEN.cross_face_edge(
		face_idx, u, v, half_size, face_stride, vel
	)
	if crossed.is_empty():
		return false

	var dest := Vector3(
		float(crossed["world_x"]),
		pos.y,
		float(crossed["world_z"])
	)
	var overshoot: float = maxf(absf(u), absf(v)) - half_size
	var max_skirt_wait: float = maxf(4.0, seam_padding - 8.0)
	if is_player and overshoot < max_skirt_wait and not _is_destination_ready(dest, grid, entity, true):
		return false

	entity.global_position = dest
	var yaw_delta: float = float(crossed.get("yaw_delta", 0.0))
	if absf(yaw_delta) > 0.0001:
		entity.rotate_object_local(Vector3.UP, yaw_delta)
	if entity is CharacterBody3D:
		(entity as CharacterBody3D).velocity = crossed["velocity"]
	return true
