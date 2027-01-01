class_name VoxelLightSampler
extends Node

## Reusable component that wraps a parent/target Node3D's opaque BaseMaterial3D
## meshes in `voxel_entity_lit.gdshader` and updates `u_instance_vlight` from the
## grid's VoxelLightEngine. Attach to any dynamic prop or static placeable.

const ENTITY_LIT_SHADER: Shader = preload("res://shaders/voxel_entity_lit.gdshader")

## If true, re-samples every time the node moves into a new voxel cell.
## If false, samples once at ready (and when `refresh_light()` is called).
@export var track_movement: bool = true
@export var sample_offset := Vector3(0.0, 0.5, 0.0)
@export var target_path: NodePath

static var _mat_cache: Dictionary = {}

var _target: Node3D = null
var _grid: Node = null
var _lit_meshes: Array[MeshInstance3D] = []
var _last_cell := Vector3i(2147483647, 2147483647, 2147483647)
var _current_vlight := Vector4(0.0, 0.0, 0.0, 1.0)
var _target_vlight := Vector4(0.0, 0.0, 0.0, 1.0)


func _ready() -> void:
	_target = (get_node_or_null(target_path) as Node3D) if not target_path.is_empty() else (get_parent() as Node3D)
	if _target == null:
		set_process(false)
		return
	_wrap_recursive(_target)
	refresh_light.call_deferred()
	set_process(track_movement and not _lit_meshes.is_empty())


func _process(delta: float) -> void:
	if _target == null or not is_instance_valid(_target) or _lit_meshes.is_empty():
		return
	_sample_cell(false)
	_current_vlight = _current_vlight.lerp(_target_vlight, clampf(10.0 * delta, 0.0, 1.0))
	_apply_vlight()


func refresh_light() -> void:
	if _target == null or not is_instance_valid(_target) or _lit_meshes.is_empty():
		return
	_sample_cell(true)
	_current_vlight = _target_vlight
	_apply_vlight()


func _sample_cell(force: bool) -> void:
	if _grid == null or not is_instance_valid(_grid):
		var tree := get_tree()
		if tree != null:
			_grid = tree.get_first_node_in_group("grid_map")
	if _grid == null or not _grid.has_method("get_light_engine"):
		return
	var cell: Vector3i = _grid.local_to_map(_grid.to_local(_target.global_position + sample_offset))
	if not force and cell == _last_cell:
		return
	_last_cell = cell
	var eng: Variant = _grid.call("get_light_engine")
	if eng != null and eng.has_method("get_light_rgba"):
		var rgba: Vector4i = eng.call("get_light_rgba", cell)
		_target_vlight = Vector4(
			float(rgba.x) / 15.0,
			float(rgba.y) / 15.0,
			float(rgba.z) / 15.0,
			float(rgba.w) / 15.0
		)


func _apply_vlight() -> void:
	for mi: MeshInstance3D in _lit_meshes:
		if is_instance_valid(mi):
			mi.set_instance_shader_parameter(&"u_instance_vlight", _current_vlight)


func _wrap_recursive(node: Node) -> void:
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			var wrapped := false
			for s in mi.mesh.get_surface_count():
				var src_mat: Material = mi.get_surface_override_material(s)
				if src_mat == null:
					src_mat = mi.mesh.surface_get_material(s)
				if src_mat is BaseMaterial3D:
					var lit: Material = _get_or_create_lit_material(src_mat as BaseMaterial3D)
					if lit != null and lit != src_mat:
						mi.set_surface_override_material(s, lit)
						wrapped = true
			if wrapped:
				mi.set_instance_shader_parameter(&"u_instance_vlight", _current_vlight)
				_lit_meshes.append(mi)
	for child in node.get_children():
		_wrap_recursive(child)


static func _get_or_create_lit_material(mat: BaseMaterial3D) -> Material:
	if (
		mat == null
		or mat.shading_mode == BaseMaterial3D.SHADING_MODE_UNSHADED
		or mat.emission_enabled
		or mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA
		or mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
	):
		return mat
	var key: int = mat.get_instance_id()
	var cached: Variant = _mat_cache.get(key)
	if cached is ShaderMaterial:
		return cached as ShaderMaterial
	var smat := ShaderMaterial.new()
	smat.shader = ENTITY_LIT_SHADER
	if mat.albedo_texture != null:
		smat.set_shader_parameter("albedo_texture", mat.albedo_texture)
		smat.set_shader_parameter("u_has_texture", 1.0)
	else:
		smat.set_shader_parameter("u_has_texture", 0.0)
	smat.set_shader_parameter("u_albedo_color", mat.albedo_color)
	smat.set_shader_parameter("u_roughness", mat.roughness)
	smat.set_shader_parameter("u_metallic", mat.metallic)
	var scissor: float = (
		mat.alpha_scissor_threshold
		if mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		else 0.0
	)
	smat.set_shader_parameter("u_alpha_scissor", scissor)
	_mat_cache[key] = smat
	return smat
