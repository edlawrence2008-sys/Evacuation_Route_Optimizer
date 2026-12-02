extends Node3D

## Evacuation mode sensor placeable.
## Outputs ON to connected Painted/Hanging wires whenever GlobalData.evacuation_mode
## is active (optionally requiring the simulation to be actively running).

@export var description: String = (
	"Monitors GlobalData.evacuation_mode and outputs a wire signal whenever "
	+ "evacuation mode is active."
)
@export var require_running_sim: bool = false
@export var invert_output: bool = false

var _output_comp: Node = null
var _screen_mat: StandardMaterial3D = null


func _ready() -> void:
	_output_comp = get_node_or_null("LogicOutput")
	var screen := get_node_or_null("StatusScreen") as MeshInstance3D
	if screen != null:
		_screen_mat = StandardMaterial3D.new()
		screen.material_override = _screen_mat

	var gd := get_node_or_null("/root/GlobalData")
	if gd != null:
		for sig_name in ["evacuation_mode_changed", "spawning_started", "spawning_stopped", "spawning_reset"]:
			if gd.has_signal(sig_name) and not gd.is_connected(sig_name, _on_state_changed):
				gd.connect(sig_name, _on_state_changed)

	_evaluate()


func _exit_tree() -> void:
	var gd := get_node_or_null("/root/GlobalData")
	if gd != null:
		for sig_name in ["evacuation_mode_changed", "spawning_started", "spawning_stopped", "spawning_reset"]:
			if gd.has_signal(sig_name) and gd.is_connected(sig_name, _on_state_changed):
				gd.disconnect(sig_name, _on_state_changed)


func _on_state_changed(_arg: Variant = null) -> void:
	_evaluate()


func _evaluate() -> void:
	var gd := get_node_or_null("/root/GlobalData")
	var evac: bool = bool(gd.get("evacuation_mode")) if gd != null else false
	var running: bool = bool(gd.get("is_spawning_enabled")) if gd != null else false

	var active: bool = evac and (not require_running_sim or running)
	var out_val: bool = (not active) if invert_output else active

	if _output_comp != null and _output_comp.has_method("set_output"):
		_output_comp.call("set_output", out_val)

	if _screen_mat != null:
		if out_val:
			_screen_mat.albedo_color = Color(1.0, 0.22, 0.14, 1.0)
			_screen_mat.emission_enabled = true
			_screen_mat.emission = Color(1.0, 0.18, 0.1, 1.0)
			_screen_mat.emission_energy_multiplier = 1.5
		else:
			_screen_mat.albedo_color = Color(0.14, 0.55, 0.28, 1.0)
			_screen_mat.emission_enabled = true
			_screen_mat.emission = Color(0.1, 0.4, 0.2, 1.0)
			_screen_mat.emission_energy_multiplier = 0.5
