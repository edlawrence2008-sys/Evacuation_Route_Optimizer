extends Node3D

## Wall/floor/ceiling electrical outlet that conducts painted & hanging wires
## straight through the solid block it is mounted on.
## Enable `always_powered` to turn this outlet into a live mains power source.

@export var description: String = (
	"Passes painted and hanging wire signals straight through the block it is "
	+ "placed on. Enable Always Powered to act as a live power source."
)
@export var always_powered: bool = false

var _indicator_mat: StandardMaterial3D = null


func _ready() -> void:
	var indicator := get_node_or_null("Indicator") as MeshInstance3D
	if indicator != null:
		_indicator_mat = StandardMaterial3D.new()
		indicator.material_override = _indicator_mat

	var src := get_node_or_null("LogicOutletSource")
	if src != null:
		src.set("output_enabled", always_powered)
		src.set("start_output", always_powered)
		if src.has_method("set_output"):
			src.call("set_output", always_powered)

	set_powered(always_powered)


func set_powered(on: bool) -> void:
	if _indicator_mat == null:
		return
	var lit: bool = on or always_powered
	if lit:
		_indicator_mat.albedo_color = Color(1.0, 0.35, 0.15, 1.0)
		_indicator_mat.emission_enabled = true
		_indicator_mat.emission = Color(1.0, 0.3, 0.1, 1.0)
		_indicator_mat.emission_energy_multiplier = 1.4
	else:
		_indicator_mat.albedo_color = Color(0.28, 0.08, 0.08, 1.0)
		_indicator_mat.emission_enabled = true
		_indicator_mat.emission = Color(0.2, 0.04, 0.04, 1.0)
		_indicator_mat.emission_energy_multiplier = 0.2
