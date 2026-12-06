class_name FlashlightComponent
extends UseComponent

## Held flashlight. Primary fire toggles the beam on/off.

@export var description: String = (
	"Primary fire toggles the flashlight beam on and off. Lights up dark "
	+ "interiors and nighttime terrain."
)
@export var start_enabled: bool = false
@export var beam_energy: float = 5.5
@export var beam_range: float = 44.0
@export var beam_angle_deg: float = 36.0
@export var lens_node_path: NodePath = NodePath("../Lens")
@export var light_node_path: NodePath = NodePath("../BeamLight")

var is_on: bool = false
var _light: SpotLight3D = null
var _lens: MeshInstance3D = null


func _ready() -> void:
	cooldown = maxf(cooldown, 0.15)
	_light = get_node_or_null(light_node_path) as SpotLight3D
	_lens = get_node_or_null(lens_node_path) as MeshInstance3D
	is_on = start_enabled
	_apply_state()


func use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	is_on = not is_on
	_apply_state()


func _apply_state() -> void:
	if _light != null:
		_light.visible = is_on
		_light.light_energy = beam_energy if is_on else 0.0
		_light.spot_range = beam_range
		_light.spot_angle = beam_angle_deg
	if _lens != null:
		var mat := _lens.get_active_material(0) as StandardMaterial3D
		if mat != null:
			mat.emission_enabled = is_on
			mat.emission_energy_multiplier = 3.0 if is_on else 0.0
