class_name FlashlightComponent
extends UseComponent

## Held flashlight. Primary fire toggles the beam on/off.
##
## BuildController detaches UseComponent from the temporary placeable scene and
## mounts it under BuildController, while FirstPersonHand (`_hand`) renders a
## visual-only copy of the meshes. To ensure the beam works reliably in-hand,
## this component manages its own SpotLight3D attached to the player camera (and
## also updates any local SpotLight3D/Lens if placed directly in a scene).

@export var description: String = (
	"Primary fire toggles the flashlight beam on and off. Lights up dark "
	+ "interiors and nighttime terrain."
)
@export var start_enabled: bool = false
@export var beam_energy: float = 5.5
@export var beam_range: float = 44.0
@export var beam_angle_deg: float = 36.0
@export var beam_color: Color = Color(1.0, 0.95, 0.84, 1.0)
@export var lens_node_path: NodePath = NodePath("../Lens")
@export var light_node_path: NodePath = NodePath("../BeamLight")

var is_on: bool = false
var _light: SpotLight3D = null
var _owned_light: SpotLight3D = null
var _lens: MeshInstance3D = null
var _actor: Node = null


func _ready() -> void:
	cooldown = maxf(cooldown, 0.15)
	_light = get_node_or_null(light_node_path) as SpotLight3D
	_lens = get_node_or_null(lens_node_path) as MeshInstance3D
	is_on = start_enabled
	_apply_state()


func _exit_tree() -> void:
	_free_owned_light()


func use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	_actor = actor
	is_on = not is_on
	_apply_state()


func tool_preview_hidden() -> void:
	if is_on:
		is_on = false
		_apply_state()


func _process(_delta: float) -> void:
	if not is_on or _owned_light == null or not is_instance_valid(_owned_light):
		return
	var cam := _resolve_camera()
	if cam != null:
		# Aim straight down the camera view from a slight forward/side offset so
		# the beam illuminates whatever the player is looking at cleanly.
		var basis: Basis = cam.global_transform.basis
		_owned_light.global_position = (
			cam.global_position
			+ basis.x * 0.22
			- basis.y * 0.14
			- basis.z * 0.35
		)
		_owned_light.global_transform.basis = basis


func _resolve_camera() -> Camera3D:
	if _actor != null and is_instance_valid(_actor):
		var cam := _actor.get_node_or_null("head/CameraSmooth/Camera3D") as Camera3D
		if cam != null:
			return cam
	var vp := get_viewport()
	if vp != null:
		return vp.get_camera_3d()
	return null


func _ensure_owned_light() -> void:
	if _owned_light != null and is_instance_valid(_owned_light):
		return
	var tree := get_tree()
	if tree == null or tree.current_scene == null:
		return
	var light := SpotLight3D.new()
	light.name = "HeldFlashlightBeam"
	light.light_color = beam_color
	light.shadow_enabled = true
	light.spot_attenuation = 1.4
	light.spot_angle_attenuation = 0.65
	tree.current_scene.add_child(light)
	_owned_light = light


func _free_owned_light() -> void:
	if _owned_light != null and is_instance_valid(_owned_light):
		_owned_light.queue_free()
	_owned_light = null


func _apply_state() -> void:
	var target_light: SpotLight3D = _light
	if target_light == null:
		if is_on:
			_ensure_owned_light()
		target_light = _owned_light

	if target_light != null and is_instance_valid(target_light):
		target_light.visible = is_on
		target_light.light_energy = beam_energy if is_on else 0.0
		target_light.light_color = beam_color
		target_light.spot_range = beam_range
		target_light.spot_angle = beam_angle_deg

	if _lens != null and is_instance_valid(_lens):
		var mat := _lens.get_active_material(0) as StandardMaterial3D
		if mat != null:
			mat.emission_enabled = is_on
			mat.emission_energy_multiplier = 3.0 if is_on else 0.0
