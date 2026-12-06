class_name HangingWireComponent
extends UseComponent

## Held hanging-wire spool. Connects two 3D points (walls, ceilings, painted
## wire texels, or devices) with a physics-simulated rope rendered as a
## 1-texel pixel spline on a plane.
## Left-click sets endpoint A then endpoint B; right-click cancels or removes
## the nearest hanging wire; Q cycles slack (tight / medium / loose).

const SLACK_PRESETS: PackedFloat32Array = [1.03, 1.12, 1.28, 1.45]

@export var description: String = (
	"Strings a hanging pixel-spline cable between two points. Left-click A then B "
	+ "to connect, right-click to cancel or cut a cable, Q or scroll to adjust slack."
)
@export_range(2.0, 64.0, 1.0) var reach: float = 28.0
@export_range(1.01, 2.0, 0.01) var slack: float = 1.12
var hide_face_indicator: bool = true

var _has_anchor_a: bool = false
var _anchor_a: Vector3 = Vector3.ZERO
var _meta_a: Dictionary = {}
var _body_a: RigidBody3D = null
var _local_a: Vector3 = Vector3.ZERO


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	var wn := _wire_network(actor)
	if wn == null:
		return

	var hit: Dictionary = _aim_anchor(actor, wn, origin, direction)
	if hit.is_empty():
		return

	begin_cooldown()
	var pos: Vector3 = hit["pos"]
	var meta: Dictionary = hit["meta"]
	var body: RigidBody3D = hit.get("body") as RigidBody3D
	var local_pt: Vector3 = body.to_local(pos) if body != null else Vector3.ZERO

	if not _has_anchor_a:
		_has_anchor_a = true
		_anchor_a = pos
		_meta_a = meta
		_body_a = body
		_local_a = local_pt
		return

	if _body_a != null and not is_instance_valid(_body_a):
		_has_anchor_a = false
		_meta_a = {}
		_body_a = null
		_local_a = Vector3.ZERO
		wn.call("hide_preview")
		return

	var a_pos: Vector3 = _body_a.to_global(_local_a) if _body_a != null else _anchor_a
	if a_pos.distance_to(pos) >= 0.15:
		wn.call("add_hanging_wire", a_pos, pos, _current_slack(), _meta_a, meta, _body_a, _local_a, body, local_pt)

	_has_anchor_a = false
	_meta_a = {}
	_body_a = null
	_local_a = Vector3.ZERO
	wn.call("hide_preview")


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	if _has_anchor_a:
		_has_anchor_a = false
		_meta_a = {}
		_body_a = null
		_local_a = Vector3.ZERO
		wn.call("hide_preview")
		return
	if not can_use(actor):
		return
	begin_cooldown()
	wn.call("remove_nearest_hanging_wire", origin, direction, 0.75)


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return

	var near_power: int = int(wn.call("get_hanging_wire_power_near", origin, direction, 0.75))
	var status_text: String = ""
	var col := Color(1.0, 0.55, 0.15, 0.95)
	if near_power == 1:
		status_text = "HANGING WIRE: POWERED (ON)"
		col = Color(0.25, 1.0, 0.35, 0.95)
	elif near_power == 0:
		status_text = "HANGING WIRE: UNPOWERED (OFF)"
		col = Color(0.85, 0.25, 0.2, 0.95)

	var hit: Dictionary = _aim_anchor(actor, wn, origin, direction)
	if _has_anchor_a:
		var a_pos: Vector3 = _body_a.to_global(_local_a) if (_body_a != null and is_instance_valid(_body_a)) else _anchor_a
		var end_pos: Vector3 = hit["pos"] if not hit.is_empty() else (origin + direction.normalized() * 6.0)
		var slack_label: String = status_text if not status_text.is_empty() else ("HANGING WIRE  |  Slack: %.2fx (Q / Scroll)" % _current_slack())
		wn.call("show_hanging_preview", a_pos, end_pos, _current_slack(), slack_label, col)
	elif not hit.is_empty() and bool((hit["meta"] as Dictionary).get("valid", false)):
		var m: Dictionary = hit["meta"]
		var cell: Vector3i = m["cell"]
		var face: int = int(m["face"])
		var u: int = int(m["u"])
		var v: int = int(m["v"])
		if status_text.is_empty() and bool(wn.call("has_wire_texel", cell, face, u, v)):
			var is_on: bool = bool(wn.call("is_texel_powered", cell, face, u, v))
			status_text = "WIRE: POWERED (ON)" if is_on else "WIRE: UNPOWERED (OFF)"
			col = Color(0.25, 1.0, 0.35, 0.95) if is_on else Color(0.85, 0.25, 0.2, 0.95)
		wn.call("show_texel_preview", cell, face, u, v, 0, status_text, col)
	else:
		wn.call("hide_preview")


func tool_preview_hidden() -> void:
	_has_anchor_a = false
	_meta_a = {}
	_body_a = null
	_local_a = Vector3.ZERO
	var wn := _wire_network(null)
	if wn != null:
		wn.call("hide_preview")


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	var best_idx: int = 0
	var best_err: float = INF
	for i in range(SLACK_PRESETS.size()):
		var err: float = absf(SLACK_PRESETS[i] - slack)
		if err < best_err:
			best_err = err
			best_idx = i
	slack = SLACK_PRESETS[(best_idx + 1) % SLACK_PRESETS.size()]
	return true


func adjust_scroll(direction_sign: float) -> bool:
	slack = clampf(snappedf(slack + direction_sign * 0.03, 0.01), 1.01, 2.0)
	return true


func _current_slack() -> float:
	return clampf(slack, 1.01, 2.0)


func _aim_anchor(actor: Node, wn: Node, origin: Vector3, direction: Vector3) -> Dictionary:
	# Check physics hit first so RigidBody3D targets (sub-levels/props) can attach cleanly.
	if actor is Node3D:
		var world: World3D = (actor as Node3D).get_world_3d()
		if world != null:
			var end: Vector3 = origin + direction.normalized() * reach
			var query := PhysicsRayQueryParameters3D.create(origin, end)
			query.collide_with_bodies = true
			query.collide_with_areas = true
			if actor is CollisionObject3D:
				query.exclude = [(actor as CollisionObject3D).get_rid()]
			var hit: Dictionary = world.direct_space_state.intersect_ray(query)
			if not hit.is_empty():
				var collider: Variant = hit.get("collider")
				if collider is RigidBody3D:
					var anchor_pos: Vector3 = hit["position"]
					var sublevel := VoxelCellHost.find_sublevel(collider as Node)
					if sublevel != null:
						anchor_pos = _snap_sublevel_texel(
							sublevel,
							hit["position"],
							hit.get("normal", Vector3.UP)
						)
					return {
						"pos": anchor_pos,
						"meta": {"valid": false},
						"body": collider,
					}

	# Snap to a voxel texel on NavGridMap.
	var surf: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if bool(surf.get("valid", false)):
		return {
			"pos": surf["world_pos"],
			"meta": surf,
			"body": null,
		}

	# Fallback: Area3D / static collider.
	if actor is Node3D:
		var world2: World3D = (actor as Node3D).get_world_3d()
		if world2 != null:
			var end2: Vector3 = origin + direction.normalized() * reach
			var query2 := PhysicsRayQueryParameters3D.create(origin, end2)
			query2.collide_with_bodies = true
			query2.collide_with_areas = true
			if actor is CollisionObject3D:
				query2.exclude = [(actor as CollisionObject3D).get_rid()]
			var hit2: Dictionary = world2.direct_space_state.intersect_ray(query2)
			if not hit2.is_empty():
				return {
					"pos": hit2["position"],
					"meta": {"valid": false},
					"body": null,
				}

	return {}


func _snap_sublevel_texel(
	sublevel: SubLevel,
	world_pos: Vector3,
	world_normal: Vector3
) -> Vector3:
	var host := VoxelCellHost.new(sublevel)
	var size := host.cell_size()
	if size.x <= 0.0001 or size.y <= 0.0001 or size.z <= 0.0001:
		return world_pos
	var cell := host.hit_cell(world_pos, world_normal)
	if not host.has_cell(cell):
		return world_pos
	var face_normal := host.local_face_normal(world_normal)
	var cell_min := host.cell_center_local(cell) - size * 0.5
	var local_hit := sublevel.to_local(world_pos)
	var rel := (local_hit - cell_min) / size

	var snapped_rel := Vector3.ZERO
	for axis in 3:
		if face_normal[axis] > 0:
			snapped_rel[axis] = 1.0 + 0.004 / size[axis]
		elif face_normal[axis] < 0:
			snapped_rel[axis] = -0.004 / size[axis]
		else:
			var texel := clampi(floori(rel[axis] * 16.0), 0, 15)
			snapped_rel[axis] = (float(texel) + 0.5) / 16.0

	return sublevel.to_global(cell_min + snapped_rel * size)


func _wire_network(actor: Node) -> Node:
	var tree: SceneTree = actor.get_tree() if (actor != null and actor.is_inside_tree()) else (Engine.get_main_loop() as SceneTree)
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("WireNetwork")
