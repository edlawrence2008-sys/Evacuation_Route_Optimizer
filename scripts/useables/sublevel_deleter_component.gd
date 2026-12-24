class_name SubLevelDeleterComponent
extends UseComponent

## Held tool for cleanly deleting SubLevels (moving/editable voxel structures).
##
## - Aim at a SubLevel: highlights it with a red wireframe box and cell count.
## - Left-click: deletes the aimed SubLevel (unbaking its nav if present).
## - Right-click (twice within 3s): deletes ALL SubLevels in the world.

const STATUS_HOLD: float = 2.4
const STATUS_FADE: float = 0.5
const CLEAR_ALL_CONFIRM_MSEC: int = 3000

@export var description: String = (
	"Aim at a SubLevel and left-click to delete it cleanly. "
	+ "Double right-click within 3 seconds to delete all SubLevels in the world."
)
@export_range(4.0, 128.0, 1.0) var reach: float = 64.0

var _preview_root: Node3D = null
var _wire_mi: MeshInstance3D = null
var _preview_key: String = ""
var _clear_confirm_until_msec: int = 0
var _last_status: String = ""
var _status_hold_until_msec: int = 0


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var sl := _aimed_sublevel(actor, origin, direction)
	if sl == null:
		_set_status("SubLevel Deleter: aim at a SubLevel to delete it.")
		_hold_status(1.4)
		return

	var count := sl.cell_count()
	delete_sublevel(actor, sl)
	_hide_preview()
	_set_status("Deleted SubLevel (%d cell(s))." % count)
	_hold_status()
	begin_cooldown()


func alt_use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	var all_sl := _find_all_sublevels(actor)
	if all_sl.is_empty():
		_clear_confirm_until_msec = 0
		_set_status("SubLevel Deleter: no SubLevels in the world.")
		_hold_status(1.6)
		return

	var now := Time.get_ticks_msec()
	if now <= _clear_confirm_until_msec:
		_clear_confirm_until_msec = 0
		var removed := delete_all_sublevels(actor)
		_hide_preview()
		_set_status("Deleted all %d SubLevel(s)." % removed)
		_hold_status()
		begin_cooldown()
		return

	_clear_confirm_until_msec = now + CLEAR_ALL_CONFIRM_MSEC
	_set_status(
		"Right-click again within 3s to DELETE ALL %d SubLevel(s)!"
		% all_sl.size()
	)
	_hold_status(3.0)
	begin_cooldown()


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var sl := _aimed_sublevel(actor, origin, direction)
	if sl == null:
		_hide_preview()
		if not _status_held():
			var total := _find_all_sublevels(actor).size()
			_set_status(
				"SubLevel Deleter: aim at a SubLevel (LMB delete · 2x RMB clear all %d)."
				% total
			)
		return

	_show_target_box(actor, sl)
	if not _status_held():
		_set_status(
			"SubLevel Deleter: LMB to delete aimed SubLevel (%d cells)."
			% sl.cell_count()
		)


func tool_preview_hidden() -> void:
	_hide_preview()
	_clear_confirm_until_msec = 0


func delete_sublevel(actor: Node, sl: SubLevel) -> bool:
	if sl == null or not is_instance_valid(sl):
		return false
	var mgr := _find_sublevel_manager(actor)
	if mgr != null:
		if mgr.has_method("unbake_nav"):
			mgr.call("unbake_nav", sl)
		if "sublevels" in mgr:
			(mgr.get("sublevels") as Array).erase(sl)
	sl.queue_free()
	return true


func delete_all_sublevels(actor: Node) -> int:
	var mgr := _find_sublevel_manager(actor)
	var list := _find_all_sublevels(actor)
	var count := 0
	for sl: SubLevel in list:
		if not is_instance_valid(sl):
			continue
		if mgr != null and mgr.has_method("unbake_nav"):
			mgr.call("unbake_nav", sl)
		sl.queue_free()
		count += 1
	if mgr != null and "sublevels" in mgr:
		(mgr.get("sublevels") as Array).clear()
	return count


func _show_target_box(actor: Node, sl: SubLevel) -> void:
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return

	if _preview_root == null or not is_instance_valid(_preview_root):
		_preview_root = Node3D.new()
		_preview_root.name = "SubLevelDeleterPreview"
		tree.current_scene.add_child(_preview_root)
		_wire_mi = MeshInstance3D.new()
		_wire_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(1.0, 0.22, 0.22, 0.95)
		mat.no_depth_test = true
		mat.disable_fog = true
		mat.render_priority = RenderOrder.XRAY_WIRE
		_wire_mi.material_override = mat
		_preview_root.add_child(_wire_mi)

	var count := sl.cell_count()
	var key := "%d|%d" % [sl.get_instance_id(), count]
	if _preview_key != key:
		_preview_key = key
		var cells: Array[Vector3i] = sl.get_store().get_all_cells()
		if not cells.is_empty():
			var mn := cells[0]
			var mx := cells[0]
			for c: Vector3i in cells:
				mn = Vector3i(mini(mn.x, c.x), mini(mn.y, c.y), mini(mn.z, c.z))
				mx = Vector3i(maxi(mx.x, c.x), maxi(mx.y, c.y), maxi(mx.z, c.z))
			var bsize := sl.block_size
			_wire_mi.mesh = _build_wire_box(
				Vector3(mn) * bsize,
				Vector3((mx - mn) + Vector3i.ONE) * bsize
			)

	_preview_root.visible = true
	_preview_root.global_transform = sl.global_transform


func _hide_preview() -> void:
	if _preview_root != null and is_instance_valid(_preview_root):
		_preview_root.visible = false


static func _build_wire_box(min_p: Vector3, size: Vector3) -> ImmediateMesh:
	var im := ImmediateMesh.new()
	im.surface_begin(Mesh.PRIMITIVE_LINES)
	var p000 := min_p
	var p100 := min_p + Vector3(size.x, 0.0, 0.0)
	var p010 := min_p + Vector3(0.0, size.y, 0.0)
	var p110 := min_p + Vector3(size.x, size.y, 0.0)
	var p001 := min_p + Vector3(0.0, 0.0, size.z)
	var p101 := min_p + Vector3(size.x, 0.0, size.z)
	var p011 := min_p + Vector3(0.0, size.y, size.z)
	var p111 := min_p + Vector3(size.x, size.y, size.z)
	for edge: Array in [
		[p000, p100], [p100, p101], [p101, p001], [p001, p000],
		[p010, p110], [p110, p111], [p111, p011], [p011, p010],
		[p000, p010], [p100, p110], [p101, p111], [p001, p011],
	]:
		im.surface_add_vertex(edge[0])
		im.surface_add_vertex(edge[1])
	im.surface_end()
	return im


func _aimed_sublevel(actor: Node, origin: Vector3, direction: Vector3) -> SubLevel:
	if not (actor is Node3D):
		return null
	var world := (actor as Node3D).get_world_3d()
	if world == null:
		return null
	var query := PhysicsRayQueryParameters3D.create(
		origin,
		origin + direction.normalized() * reach
	)
	if actor is CollisionObject3D:
		query.exclude = [(actor as CollisionObject3D).get_rid()]
	var hit := world.direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return null
	var node: Node = hit.get("collider") as Node
	while node != null:
		if node is SubLevel:
			return node as SubLevel
		node = node.get_parent()
	return null


func _find_sublevel_manager(actor: Node) -> SubLevelManager:
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return null
	for node: Node in tree.current_scene.find_children("*", "SubLevelManager", true, false):
		return node as SubLevelManager
	return null


func _find_all_sublevels(actor: Node) -> Array[SubLevel]:
	var out: Array[SubLevel] = []
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return out
	for node: Node in tree.current_scene.find_children("*", "SubLevel", true, false):
		if node is SubLevel and is_instance_valid(node):
			out.append(node as SubLevel)
	return out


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
	if hud != null and hud.has_method("show_build_label"):
		hud.call("show_build_label", text, STATUS_HOLD, STATUS_FADE)


func _hold_status(duration: float = STATUS_HOLD) -> void:
	_status_hold_until_msec = Time.get_ticks_msec() + int(maxf(duration, 0.0) * 1000.0)


func _status_held() -> bool:
	return Time.get_ticks_msec() < _status_hold_until_msec
