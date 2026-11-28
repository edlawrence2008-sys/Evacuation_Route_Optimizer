class_name DupeGunComponent
extends UseComponent

## GMod-style dupe gun for sub-levels. Aim at a moving structure and press
## primary fire to create a copy of its local cells, orientation and attached
## placeables in front of the camera. The copy is a normal editable SubLevel and
## is saved with the map's sub-level list.
##
## While aiming, a translucent box preview shows exactly where the copy will
## land, and the build label reports how many cells/props are about to be
## copied and how far away the destination is.

@export var description: String = (
	"Primary fire duplicates the aimed sub-level, including its cells, "
	+ "orientation and attached placeables. The copy is a normal editable "
	+ "structure and is saved with the map. While aiming, a ghost shows where "
	+ "the copy will appear."
)
@export_range(2.0, 128.0, 1.0) var reach: float = 32.0
## Minimum gap added in front of the original body.
@export_range(0.5, 20.0, 0.25) var copy_gap: float = 1.5

const PREVIEW_COLOR := Color(0.30, 1.00, 0.60, 0.32)
## How long the aim/copy messages stay fully visible before fading.
const STATUS_HOLD := 2.2
const STATUS_FADE := 0.5

## Destination ghost, parented to the current scene so it is not dragged along
## by the build controller or the source body.
var _preview_root: Node3D = null
var _preview_instance: MultiMeshInstance3D = null
var _preview_material: StandardMaterial3D = null
var _preview_key: String = ""
var _last_status: String = ""
## Keeps a click result on screen while the per-frame aim readout would
## otherwise replace it on the very next frame.
var _status_hold_until_msec: int = 0


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()

	var aim := _resolve_aim(actor, origin, direction)
	if not bool(aim.get("ok", false)):
		_hide_preview()
		_set_status("Dupe: %s" % _failure_text(String(aim.get("reason", ""))))
		_hold_status(1.2)
		return

	var sublevel: SubLevel = aim["sublevel"]
	var offset: Vector3 = aim["offset"]
	var manager: Variant = aim["manager"]
	var copy: Variant = manager.call("duplicate_sublevel", sublevel, offset)
	if copy == null:
		_hide_preview()
		_set_status("Dupe: copy failed (the structure could not be duplicated).")
		_hold_status(1.2)
		return

	var props := _count_placeables(sublevel)
	_set_status(
		"Copied %d cell(s)%s -> %.1f m %s."
		% [
			sublevel.cells.size(),
			" + %d prop(s)" % props if props > 0 else "",
			offset.length(),
			_direction_word(direction),
		]
	)
	_hold_status()
	print("Dupe Gun: duplicated sub-level.")


func tool_preview(
	actor: Node,
	origin: Vector3,
	direction: Vector3
) -> void:
	var aim := _resolve_aim(actor, origin, direction)
	if not bool(aim.get("ok", false)):
		_hide_preview()
		if not _status_held():
			_set_status(
				"Dupe: %s" % _failure_text(String(aim.get("reason", "")))
			)
		return

	var sublevel: SubLevel = aim["sublevel"]
	var offset: Vector3 = aim["offset"]
	_show_preview(sublevel, offset)

	if _status_held():
		return

	var props := _count_placeables(sublevel)
	_set_status(
		"Dupe: %d cell(s)%s. Click to copy %.1f m %s."
		% [
			sublevel.cells.size(),
			", %d prop(s)" % props if props > 0 else "",
			offset.length(),
			_direction_word(direction),
		]
	)


func tool_preview_hidden() -> void:
	_hide_preview()
	_last_status = ""
	_status_hold_until_msec = 0


## Raycasts the aim direction and resolves the target sub-level, manager and
## copy offset. Returns {ok, reason} on failure so callers can report why.
func _resolve_aim(
	actor: Node,
	origin: Vector3,
	direction: Vector3
) -> Dictionary:
	var from: Vector3 = origin
	var to: Vector3 = from + direction.normalized() * reach
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collide_with_areas = false
	query.collide_with_bodies = true
	query.collision_mask = 1 | SubLevel.SUBLEVEL_LAYER

	if actor is CollisionObject3D:
		query.exclude = [(actor as CollisionObject3D).get_rid()]

	var hit: Dictionary = actor.get_world_3d().direct_space_state.intersect_ray(
		query
	)
	if hit.is_empty():
		return {"ok": false, "reason": "no_hit"}

	var sublevel := _find_sublevel(hit.get("collider"))
	if sublevel == null:
		return {"ok": false, "reason": "not_sublevel"}
	if sublevel.cells.is_empty():
		return {"ok": false, "reason": "empty"}

	var grid := get_tree().get_first_node_in_group("grid_map")
	if grid == null or not grid.has_method("get_sublevel_manager"):
		return {"ok": false, "reason": "no_grid"}
	var manager: Variant = grid.call("get_sublevel_manager")
	if manager == null or not manager.has_method("duplicate_sublevel"):
		return {"ok": false, "reason": "no_manager"}

	var size := sublevel.world_aabb().size.length()
	var offset := (
		direction.normalized() * (maxf(size * 0.75, copy_gap) + 1.0)
	)
	return {
		"ok": true,
		"sublevel": sublevel,
		"manager": manager,
		"offset": offset,
	}


func _show_preview(sublevel: SubLevel, offset: Vector3) -> void:
	if not is_inside_tree():
		return
	var host: Node = get_tree().current_scene
	if host == null:
		return

	if not is_instance_valid(_preview_root) or _preview_root.get_parent() != host:
		_build_preview_root(host, sublevel.block_size)

	if _preview_root == null or _preview_instance == null:
		return

	var source := sublevel.global_transform
	_preview_root.global_transform = Transform3D(
		source.basis,
		source.origin + offset
	)
	_preview_root.visible = true

	var key := "%d|%d" % [
		sublevel.get_instance_id(),
		sublevel.cells.size(),
	]
	if key == _preview_key:
		return
	_preview_key = key
	_rebuild_preview_cells(sublevel)


func _build_preview_root(host: Node, block_size: Vector3) -> void:
	_free_preview_root()

	_preview_root = Node3D.new()
	_preview_root.name = "DupeGunPreview"
	host.add_child(_preview_root)

	_preview_instance = MultiMeshInstance3D.new()
	_preview_instance.name = "Cells"
	_preview_instance.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	)
	_preview_instance.physics_interpolation_mode = (
		Node.PHYSICS_INTERPOLATION_MODE_OFF
	)

	var box := BoxMesh.new()
	box.size = block_size * 0.98
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.mesh = box
	multimesh.instance_count = 0
	_preview_instance.multimesh = multimesh

	_preview_material = StandardMaterial3D.new()
	_preview_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_preview_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_preview_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_preview_material.albedo_color = PREVIEW_COLOR
	_preview_instance.material_override = _preview_material

	_preview_root.add_child(_preview_instance)
	_preview_root.visible = false


func _rebuild_preview_cells(sublevel: SubLevel) -> void:
	var multimesh := _preview_instance.multimesh
	if multimesh == null:
		return

	var cells: Array = sublevel.cells.keys()
	multimesh.instance_count = cells.size()
	for index in cells.size():
		var cell: Vector3i = cells[index]
		multimesh.set_instance_transform(
			index,
			Transform3D(Basis.IDENTITY, sublevel.cell_center_local(cell))
		)


func _hide_preview() -> void:
	if is_instance_valid(_preview_root):
		_preview_root.visible = false
	_preview_key = ""


func _free_preview_root() -> void:
	if is_instance_valid(_preview_root):
		_preview_root.queue_free()
	_preview_root = null
	_preview_instance = null
	_preview_material = null
	_preview_key = ""


func _exit_tree() -> void:
	_free_preview_root()


func _count_placeables(sublevel: SubLevel) -> int:
	var count := 0
	for child in sublevel.get_children():
		if child is Node3D and child.is_in_group("placeables"):
			count += 1
	return count


## "ahead"/"up"/"down" so the message matches where the ghost is.
func _direction_word(direction: Vector3) -> String:
	var dir := direction.normalized()
	if dir.y > 0.55:
		return "up"
	if dir.y < -0.55:
		return "down"
	return "ahead"


func _failure_text(reason: String) -> String:
	match reason:
		"no_hit":
			return "nothing under the crosshair."
		"not_sublevel":
			return "aim at a moving structure (the kind the physics gun moves)."
		"empty":
			return "that structure has no cells to copy."
		"no_grid":
			return "the world grid is not ready."
		"no_manager":
			return "the sub-level manager is not ready."
		_:
			return "cannot copy that."


## Transient build label so the player gets confirmation even if the copy
## spawns outside the current view.
func _set_status(text: String) -> void:
	if text == _last_status:
		return
	_last_status = text

	var hud: Node = null
	var controller := get_parent()
	if controller != null:
		var value: Variant = controller.get("hud_manager")
		if value is Node:
			hud = value
	if hud == null or not hud.has_method("show_build_label"):
		return
	hud.call("show_build_label", text, STATUS_HOLD, STATUS_FADE)


## Keeps a click result visible instead of letting the aim readout replace it
## on the next frame.
func _hold_status(duration: float = STATUS_HOLD) -> void:
	_status_hold_until_msec = Time.get_ticks_msec() + int(
		maxf(duration, 0.0) * 1000.0
	)


func _status_held() -> bool:
	return Time.get_ticks_msec() < _status_hold_until_msec


func _find_sublevel(node: Variant) -> SubLevel:
	var current := node as Node
	while current != null:
		if current is SubLevel:
			return current as SubLevel
		current = current.get_parent()
	return null
