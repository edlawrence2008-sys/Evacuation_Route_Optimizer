class_name LogicLampComponent
extends PoweredComponent

## Example powered device: switches a Light3D (and optionally an emission
## material) when the logic signal changes.

@export var light_path: NodePath
@export var on_energy: float = 2.0
@export var off_energy: float = 0.0
@export_range(1, 15, 1) var voxel_light_level: int = 14
@export var voxel_light_color: Color = Color(1.0, 0.92, 0.78, 1.0)

var _light: Light3D = null
var _base_shadow_enabled: bool = false
var _emitted_cell: Vector3i = Vector3i(2147483647, 2147483647, 2147483647)
var _emitted_active: bool = false


func _ready() -> void:
	super._ready()
	_light = get_node_or_null(light_path) as Light3D
	if _light == null:
		_light = _find_light(get_parent())
	if _light != null:
		_base_shadow_enabled = _light.shadow_enabled
	# Defer initial emitter registration so spawners/loaders that call add_child()
	# before setting global_transform never register a ghost light at (0, 0, 0).
	_apply_power.call_deferred()


func _exit_tree() -> void:
	_clear_voxel_emitter()


func _find_light(root: Node) -> Light3D:
	if root == null:
		return null
	for node in root.find_children("*", "Light3D", true, false):
		return node as Light3D
	return null


func _find_grid() -> Node:
	var tree := get_tree()
	if tree == null:
		return null
	return tree.get_first_node_in_group("grid_map")


func _clear_voxel_emitter() -> void:
	if not _emitted_active:
		return
	_emitted_active = false
	var grid := _find_grid()
	if grid != null and grid.has_method("remove_voxel_light_emitter"):
		grid.call("remove_voxel_light_emitter", _emitted_cell)


func _apply_power() -> void:
	var grid := _find_grid()
	var use_vlight: bool = grid != null and "voxel_lighting_enabled" in grid and bool(grid.get("voxel_lighting_enabled"))
	if _light != null:
		if use_vlight:
			# Keep a shadowless local fill for nearby NPCs/props without 6x shadow pass cost.
			_light.shadow_enabled = false
			_light.light_energy = (on_energy * 0.45) if powered else off_energy
		else:
			_light.shadow_enabled = _base_shadow_enabled
			_light.light_energy = on_energy if powered else off_energy

	if use_vlight and powered and get_parent() is Node3D:
		var pos := (get_parent() as Node3D).global_position
		var cell: Vector3i = grid.local_to_map(grid.to_local(pos))
		if _emitted_active and _emitted_cell != cell:
			_clear_voxel_emitter()
		_emitted_cell = cell
		_emitted_active = true
		var emit_color: Color = _light.light_color if _light != null else voxel_light_color
		grid.call("set_voxel_light_emitter", cell, voxel_light_level, emit_color)
	else:
		_clear_voxel_emitter()
