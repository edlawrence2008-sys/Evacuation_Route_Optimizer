class_name ModelImporterComponent
extends UseableUIComponent

## Held 3D Model Importer & Stamper tool.
##
## - Right-click (or left-click when no model is loaded): opens the 3D Model
##   Importer overlay to load a .glb/.gltf file or pick a saved blueprint.
## - Q: rotates the loaded blueprint 90 degrees around Y.
## - Left-click on a surface: stamps the loaded blueprint into the world grid
##   (or as a movable SubLevel if toggled in the importer).

const IMPORTER_SCENE := preload("res://scenes/menu/model_importer.tscn")
const BLUEPRINT_STORE := preload("res://scripts/model_importer/model_blueprint_store.gd")

@export var description: String = (
	"Right-click to open the 3D Model Importer (.glb/.gltf -> voxels) or pick a "
	+ "saved blueprint. Press Q to rotate 90 degrees, then left-click any surface "
	+ "to stamp it into the world or as a movable SubLevel."
)
@export_range(4.0, 128.0, 1.0) var reach: float = 48.0

var _blueprint: Dictionary = {}
var _as_sublevel: bool = false
var _rot_steps: int = 0
var _bp_version: int = 0

var _preview_root: Node3D = null
var _preview_mm: MultiMeshInstance3D = null
var _preview_key: String = ""


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if is_ui_open():
		return
	if _blueprint.is_empty():
		open_ui(actor)
		return

	var hit := _raycast(actor, origin, direction)
	if hit.is_empty():
		return

	var grid := _find_grid(actor)
	if grid == null:
		return

	var anchor := _anchor_cell_from_hit(grid, hit)
	if _as_sublevel:
		var mgr := _find_sublevel_manager(actor)
		if mgr != null:
			BLUEPRINT_STORE.stamp_to_sublevel(_blueprint, grid, mgr, anchor, _rot_steps)
			begin_cooldown()
			return

	BLUEPRINT_STORE.stamp_to_grid(_blueprint, grid, anchor, _rot_steps, true)
	begin_cooldown()


func alt_use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if is_ui_open():
		close_ui()
	else:
		open_ui(actor)


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	if is_ui_open() or _blueprint.is_empty():
		return false
	_rot_steps = (_rot_steps + 1) % 4
	_preview_key = ""
	return true


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if is_ui_open() or _blueprint.is_empty():
		_hide_preview()
		return
	var hit := _raycast(actor, origin, direction)
	if hit.is_empty():
		_hide_preview()
		return
	var grid := _find_grid(actor)
	if grid == null:
		_hide_preview()
		return

	var anchor := _anchor_cell_from_hit(grid, hit)
	_show_preview(actor, grid, anchor)


func tool_preview_hidden() -> void:
	_hide_preview()
	super.tool_preview_hidden()


func _create_overlay(actor: Node) -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.layer = 95

	var importer := IMPORTER_SCENE.instantiate()
	importer.set("overlay_mode", true)
	var grid := _find_grid(actor)
	if grid != null and grid.mesh_library != null:
		importer.call("set_mesh_library", grid.mesh_library)

	importer.connect("blueprint_selected", func(bp: Dictionary, as_sublevel: bool) -> void:
		_blueprint = bp
		_as_sublevel = as_sublevel
		_rot_steps = 0
		_bp_version += 1
		_preview_key = ""
		close_ui()
	)
	importer.connect("closed", func() -> void:
		close_ui()
	)
	layer.add_child(importer)
	return layer


func _anchor_cell_from_hit(grid: NavGridMap, hit: Dictionary) -> Vector3i:
	var pos: Vector3 = hit.get("position", Vector3.ZERO)
	var normal: Vector3 = hit.get("normal", Vector3.UP)
	if normal.length_squared() < 0.0001:
		normal = Vector3.UP
	var nudged := pos + normal.normalized() * 0.1
	var local_p := grid.to_local(nudged)
	return Vector3i(
		floori(local_p.x / grid.cell_size.x),
		floori(local_p.y / grid.cell_size.y),
		floori(local_p.z / grid.cell_size.z)
	)


func _show_preview(actor: Node, grid: NavGridMap, anchor: Vector3i) -> void:
	var tree := actor.get_tree()
	if tree == null or tree.current_scene == null:
		return

	if _preview_root == null or not is_instance_valid(_preview_root):
		_preview_root = Node3D.new()
		_preview_root.name = "ModelImporterPreview"
		tree.current_scene.add_child(_preview_root)
		_preview_mm = MultiMeshInstance3D.new()
		_preview_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := StandardMaterial3D.new()
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.render_priority = RenderOrder.BUILD_GHOST
		mat.albedo_color = Color(0.30, 0.85, 1.0, 0.42)
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_preview_mm.material_override = mat
		_preview_root.add_child(_preview_mm)

	var key := "%d|%d" % [_bp_version, _rot_steps]
	if _preview_key != key:
		_preview_key = key
		var cells_raw: Variant = _blueprint.get("cells", [])
		var cells_arr: Array = cells_raw if cells_raw is Array else []
		var orig_size := BLUEPRINT_STORE.blueprint_size(_blueprint)
		var rot_sz := BLUEPRINT_STORE.rotated_size(orig_size, _rot_steps)
		var center_xz := Vector3i(rot_sz.x / 2, 0, rot_sz.z / 2)

		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		var box := BoxMesh.new()
		box.size = grid.cell_size * 0.96
		mm.mesh = box
		mm.instance_count = cells_arr.size()
		for i in cells_arr.size():
			var row: Array = cells_arr[i]
			var lc := BLUEPRINT_STORE.rotate_cell(
				Vector3i(int(row[0]), int(row[1]), int(row[2])),
				orig_size,
				_rot_steps
			) - center_xz
			var pos := Vector3(
				(float(lc.x) + 0.5) * grid.cell_size.x,
				(float(lc.y) + 0.5) * grid.cell_size.y,
				(float(lc.z) + 0.5) * grid.cell_size.z
			)
			mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, pos))
		_preview_mm.multimesh = mm

	_preview_root.visible = true
	_preview_root.global_position = grid.to_global(Vector3(anchor) * grid.cell_size)


func _hide_preview() -> void:
	if _preview_root != null and is_instance_valid(_preview_root):
		_preview_root.visible = false


func _raycast(actor: Node, origin: Vector3, direction: Vector3) -> Dictionary:
	if not (actor is Node3D):
		return {}
	var world := (actor as Node3D).get_world_3d()
	if world == null:
		return {}
	var query := PhysicsRayQueryParameters3D.create(
		origin,
		origin + direction.normalized() * reach
	)
	if actor is CollisionObject3D:
		query.exclude = [(actor as CollisionObject3D).get_rid()]
	return world.direct_space_state.intersect_ray(query)


func _find_grid(actor: Node) -> NavGridMap:
	var tree := actor.get_tree() if actor != null else null
	if tree == null:
		return null
	var g := tree.get_first_node_in_group("gridmap")
	if g is NavGridMap:
		return g as NavGridMap
	if tree.current_scene != null:
		for node: Node in tree.current_scene.find_children("*", "NavGridMap", true, false):
			return node as NavGridMap
	return null


func _find_sublevel_manager(actor: Node) -> SubLevelManager:
	var tree := actor.get_tree() if actor != null else null
	if tree == null or tree.current_scene == null:
		return null
	for node: Node in tree.current_scene.find_children("*", "SubLevelManager", true, false):
		return node as SubLevelManager
	return null
