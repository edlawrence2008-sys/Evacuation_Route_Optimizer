class_name DupeGunComponent
extends UseComponent

## Two-step GMod-style dupe gun for sub-levels:
##   - secondary fire (right click) on a moving structure loads a snapshot;
##   - primary fire (left click) places a copy of it at the aimed surface.
##
## The loaded copy stays available, so left-click can stamp several copies.
## While aiming, a ghost of the copy follows the crosshair and a floating label
## says where it will land.

@export var description: String = (
	"Right-click a moving structure to load a duplicate of it, then left-click "
	+ "a surface to place a copy exactly at the crosshair. The copy keeps the "
	+ "saved cells, orientation and attached placeables, is a normal editable "
	+ "structure and is saved with the map. The loaded copy stays available for "
	+ "repeated placement."
)
@export_range(2.0, 128.0, 1.0) var reach: float = 32.0
## Small gap between the copy and the surface it is placed against.
@export_range(0.0, 1.0, 0.01) var surface_gap: float = 0.05

const PICK_COLOR := Color(0.35, 0.80, 1.00, 0.36)
const PLACE_COLOR := Color(0.30, 1.00, 0.62, 0.40)
## How long the aim/copy messages stay fully visible before fading.
const STATUS_HOLD := 2.2
const STATUS_FADE := 0.5

## Snapshot captured by right-click, stored in a VoxelSectionStore.
var _has_saved: bool = false
var _saved_source: SubLevel = null
var _saved_basis: Basis = Basis.IDENTITY
var _saved_store: VoxelSectionStore = VoxelSectionStore.new()
var _saved_cell_count: int = 0
var _saved_block_size: Vector3 = Vector3.ONE
var _saved_local_center: Vector3 = Vector3.ZERO
var _saved_local_half: Vector3 = Vector3.ZERO
var _saved_props: int = 0
## Increments on every pick so the place ghost rebuilds after a re-pick.
var _save_version: int = 0

## Destination ghost, parented to the current scene so it is not dragged along
## by the build controller or the source body.
var _preview_root: Node3D = null
var _preview_instance: MultiMeshInstance3D = null
var _preview_material: StandardMaterial3D = null
var _preview_label: Label3D = null
var _preview_block_size: Vector3 = Vector3.ZERO
var _preview_key: String = ""
var _last_status: String = ""
## Keeps a click result on screen while the per-frame aim readout would
## otherwise replace it on the very next frame.
var _status_hold_until_msec: int = 0


## Save/place is a fast two-click flow, so it ignores the base tool cooldown.
func can_use(_actor: Node) -> bool:
	return true


## Left click: place the loaded copy at the aimed surface.
func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not _has_saved:
		_set_status("Dupe: right-click a moving structure to pick it up first.")
		_hold_status(1.2)
		return
	if not is_instance_valid(_saved_source):
		_clear_saved("Dupe: the saved structure is gone. Right-click another.")
		_hold_status(1.2)
		return

	var place := _placement_at_crosshair(actor, origin, direction)
	if place.is_empty():
		_set_status("Dupe: aim at a surface to place the copy.")
		_hold_status(1.2)
		return

	var manager: Variant = _sublevel_manager()
	if manager == null:
		_set_status("Dupe: the sub-level manager is not ready.")
		_hold_status(1.2)
		return

	var target: Transform3D = place["transform"]
	var copy: Variant = manager.call(
		"duplicate_snapshot",
		_saved_source,
		_saved_store.to_cell_dict(),
		target
	)
	if copy == null:
		_set_status("Dupe: copy failed (the structure could not be duplicated).")
		_hold_status(1.2)
		return

	_set_status(
		"Placed %d cell(s)%s. Still loaded - left-click to place another."
		% [
			_saved_cell_count,
			" + %d prop(s)" % _saved_props if _saved_props > 0 else "",
		]
	)
	_hold_status()


## Right click: load the aimed structure as the dupe template.
func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var sublevel := _aimed_sublevel(actor, origin, direction)
	if sublevel == null:
		_set_status("Dupe: right-click a moving structure to pick it up.")
		_hold_status(1.2)
		return

	_save_source(sublevel)
	_hold_status()


## Every frame while held: highlight the pick target, or show the placement
## ghost at the crosshair when a template is loaded.
func tool_preview(
	actor: Node,
	origin: Vector3,
	direction: Vector3
) -> void:
	if _has_saved:
		if not is_instance_valid(_saved_source):
			_clear_saved("Dupe: the saved structure is gone. Right-click another.")
			_hold_status(1.2)
			return

		var place := _placement_at_crosshair(actor, origin, direction)
		if place.is_empty():
			_hide_preview()
			if not _status_held():
				_set_status("Dupe: aim at a surface to place the copy.")
			return

		_show_preview(
			place["transform"],
			_saved_store,
			_saved_block_size,
			_label_text(
				"PLACE",
				_saved_cell_count,
				_saved_props,
				float(place["distance"]),
				String(place["where"])
			),
			PLACE_COLOR,
			"place|%d|%d" % [_save_version, _saved_cell_count]
		)
		if not _status_held():
			_set_status(
				"Dupe: left-click to place %d cell(s)%s here."
				% [
					_saved_cell_count,
					", %d prop(s)" % _saved_props if _saved_props > 0 else "",
				]
			)
		return

	var sublevel := _aimed_sublevel(actor, origin, direction)
	if sublevel == null:
		_hide_preview()
		if not _status_held():
			_set_status("Dupe: right-click a moving structure to pick it up.")
		return

	var props := _count_placeables(sublevel)
	var count := sublevel.cell_count()
	_show_preview(
		sublevel.get_global_transform_interpolated(),
		sublevel.get_store(),
		sublevel.block_size,
		_label_text("PICK UP", count, props, -1.0, ""),
		PICK_COLOR,
		"pick|%d|%d" % [sublevel.get_instance_id(), count]
	)
	if not _status_held():
		_set_status(
			"Dupe: right-click to pick up %d cell(s)%s."
			% [
				count,
				", %d prop(s)" % props if props > 0 else "",
			]
		)


func tool_preview_hidden() -> void:
	_hide_preview()
	_last_status = ""
	_status_hold_until_msec = 0


func _save_source(sublevel: SubLevel) -> void:
	_saved_source = sublevel
	_saved_basis = sublevel.global_transform.basis
	_saved_store.from_cell_dict(sublevel.get_store().to_cell_dict())
	_saved_cell_count = _saved_store.cell_count()
	_saved_block_size = sublevel.block_size
	var bounds := _local_bounds(_saved_store.get_all_cells(), _saved_block_size)
	_saved_local_center = bounds["center"]
	_saved_local_half = bounds["half"]
	_saved_props = _count_placeables(sublevel)
	_has_saved = true
	_save_version += 1

	_set_status(
		"Dupe loaded: %d cell(s)%s. Left-click a surface to place."
		% [
			_saved_cell_count,
			" + %d prop(s)" % _saved_props if _saved_props > 0 else "",
		]
	)


func _clear_saved(message: String) -> void:
	_has_saved = false
	_saved_source = null
	_saved_store.clear()
	_saved_cell_count = 0
	_hide_preview()
	_set_status(message)


## Raycasts the crosshair surface and returns the copy transform that sits
## against it, keeping the saved orientation.
func _placement_at_crosshair(
	actor: Node,
	origin: Vector3,
	direction: Vector3
) -> Dictionary:
	var hit := _raycast(actor, origin, direction)
	if hit.is_empty():
		return {}

	var normal: Vector3 = hit.get("normal", Vector3.UP)
	if normal.length_squared() < 0.0001:
		normal = Vector3.UP
	normal = normal.normalized()

	var support := _support_along(_saved_basis, _saved_local_half, normal)
	var hit_position: Vector3 = hit.get("position", origin)
	var center: Vector3 = hit_position + normal * (support + surface_gap)
	var body_origin: Vector3 = (
		center - _saved_basis * _saved_local_center
	)

	var flat := _flat_forward(direction, actor)
	var to_copy := Vector3(center.x - origin.x, 0.0, center.z - origin.z)
	var right := flat.cross(Vector3.UP).normalized()
	return {
		"transform": Transform3D(_saved_basis, body_origin),
		"center": center,
		"distance": origin.distance_to(center),
		"where": _relative_direction(to_copy, flat, right),
	}


func _aimed_sublevel(
	actor: Node,
	origin: Vector3,
	direction: Vector3
) -> SubLevel:
	var hit := _raycast(actor, origin, direction)
	if hit.is_empty():
		return null
	var collider: Object = hit.get("collider")
	return VoxelCellHost.find_sublevel(collider as Node) if collider is Node else null


func _raycast(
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

	return actor.get_world_3d().direct_space_state.intersect_ray(query)


func _sublevel_manager() -> Variant:
	var grid := get_tree().get_first_node_in_group("grid_map")
	if grid == null or not grid.has_method("get_sublevel_manager"):
		return null
	var manager: Variant = grid.call("get_sublevel_manager")
	if manager == null or not manager.has_method("duplicate_snapshot"):
		return null
	return manager


func _local_bounds(cells: Array[Vector3i], block_size: Vector3) -> Dictionary:
	var min_local := Vector3.INF
	var max_local := -Vector3.INF

	for cell: Vector3i in cells:
		var point: Vector3 = Vector3(cell) * block_size
		min_local = min_local.min(point)
		max_local = max_local.max(point)

	return {
		"center": (min_local + max_local) * 0.5,
		"half": (max_local - min_local) * 0.5 + block_size * 0.5,
	}


## Support distance of the saved oriented box along a world direction.
func _support_along(basis: Basis, half: Vector3, dir: Vector3) -> float:
	return (
		absf(basis.x.dot(dir)) * half.x
		+ absf(basis.y.dot(dir)) * half.y
		+ absf(basis.z.dot(dir)) * half.z
	)


func _flat_forward(direction: Vector3, actor: Node) -> Vector3:
	var flat := Vector3(direction.x, 0.0, direction.z)
	if flat.length_squared() < 0.0001 and actor is Node3D:
		flat = -(actor as Node3D).global_transform.basis.z
		flat.y = 0.0
	if flat.length_squared() < 0.0001:
		flat = Vector3.FORWARD
	return flat.normalized()


func _show_preview(
	xform: Transform3D,
	store: VoxelSectionStore,
	block_size: Vector3,
	label_text: String,
	color: Color,
	key: String
) -> void:
	if not is_inside_tree() or store == null or store.cell_count() == 0:
		return
	var host: Node = get_tree().current_scene
	if host == null:
		return

	if (
		not is_instance_valid(_preview_root)
		or _preview_root.get_parent() != host
		or not _preview_block_size.is_equal_approx(block_size)
	):
		_build_preview_root(host, block_size)

	if _preview_root == null or _preview_instance == null:
		return

	_preview_root.global_transform = xform
	_preview_root.visible = true

	if _preview_material != null:
		_preview_material.albedo_color = _pulse_color(color)
	if _preview_label != null:
		_preview_label.text = label_text

	if key == _preview_key:
		return
	_preview_key = key
	_rebuild_preview_store(store, block_size)


func _build_preview_root(host: Node, block_size: Vector3) -> void:
	_free_preview_root()

	_preview_root = Node3D.new()
	_preview_root.name = "DupeGunPreview"
	host.add_child(_preview_root)
	_preview_block_size = block_size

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
	_preview_material.no_depth_test = true
	_preview_material.render_priority = RenderOrder.XRAY_FILL
	_preview_material.albedo_color = PICK_COLOR
	_preview_instance.material_override = _preview_material

	# Floating tag at the destination, readable through geometry. It is the
	# main "where will it go" cue when the copy lands behind other geometry.
	_preview_label = Label3D.new()
	_preview_label.name = "CopyLabel"
	_preview_label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	_preview_label.no_depth_test = true
	_preview_label.fixed_size = true
	_preview_label.font_size = 44
	_preview_label.pixel_size = 0.0022
	_preview_label.outline_size = 14
	_preview_label.outline_modulate = Color(0.02, 0.06, 0.03, 0.92)
	_preview_label.modulate = Color(0.72, 1.0, 0.82, 1.0)
	_preview_label.render_priority = RenderOrder.XRAY_LABEL
	_preview_label.alpha_cut = Label3D.ALPHA_CUT_DISCARD

	_preview_root.add_child(_preview_instance)
	_preview_root.add_child(_preview_label)
	_preview_root.visible = false


func _rebuild_preview_store(store: VoxelSectionStore, block_size: Vector3) -> void:
	var multimesh := _preview_instance.multimesh
	if multimesh == null or store == null:
		return

	var keys: Array[Vector3i] = store.get_all_cells()
	multimesh.instance_count = keys.size()

	var min_local := Vector3.INF
	var max_local := -Vector3.INF

	for index in keys.size():
		var cell: Vector3i = keys[index]
		var point: Vector3 = Vector3(cell) * block_size
		min_local = min_local.min(point)
		max_local = max_local.max(point)
		multimesh.set_instance_transform(
			index,
			Transform3D(Basis.IDENTITY, point)
		)

	if _preview_label != null and not keys.is_empty():
		_preview_label.position = Vector3(
			(min_local.x + max_local.x) * 0.5,
			(min_local.y + max_local.y) * 0.5 + block_size.y * 0.5 + 0.5,
			(min_local.z + max_local.z) * 0.5
		)


func _label_text(
	action: String,
	cells: int,
	props: int,
	distance: float,
	where: String
) -> String:
	var text := "%s  %d cells" % [action, cells]
	if props > 0:
		text += " + %d props" % props
	if distance < 0.0:
		return text
	return "%s\n%.1f m %s" % [text, distance, where]


func _pulse_color(base: Color) -> Color:
	var pulse := 0.34 + 0.07 * sin(Time.get_ticks_msec() * 0.004)
	return Color(base.r, base.g, base.b, pulse)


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
	_preview_label = null
	_preview_block_size = Vector3.ZERO
	_preview_key = ""


func _exit_tree() -> void:
	_free_preview_root()


func _count_placeables(sublevel: SubLevel) -> int:
	var count := 0
	for child in sublevel.get_children():
		if child is Node3D and child.is_in_group("placeables"):
			count += 1
	return count


## Relative to the player: ahead/right/left/behind. Keeps the message aligned
## with what the ghost shows.
func _relative_direction(
	to_copy: Vector3,
	forward: Vector3,
	right: Vector3
) -> String:
	var forward_dot := to_copy.dot(forward)
	var right_dot := to_copy.dot(right)

	if absf(right_dot) > absf(forward_dot) * 0.85:
		return "to your right" if right_dot > 0.0 else "to your left"
	if forward_dot < 0.0:
		return "behind you"
	return "ahead"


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
