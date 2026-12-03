extends Node3D

## Configurable 2-input / 1-output logic gate placeable (AND, OR, NOT, NAND,
## NOR, XOR, XNOR). Press E to cycle gate type in-world, or pick it from the
## Property tab before placing.

const GATE_TYPES: Array[String] = ["AND", "OR", "NOT", "NAND", "NOR", "XOR", "XNOR"]

@export var description: String = (
	"Configurable logic gate with Input A (blue), Input B (cyan), and Output (red) "
	+ "terminals. Press E on the gate to cycle its logic function."
)
@export_enum("AND", "OR", "NOT", "NAND", "NOR", "XOR", "XNOR") var gate_type: String = "AND"
@export var invert_output: bool = false

var _gate_comp: Node = null
var _label: Label3D = null
var _led_mat: StandardMaterial3D = null


func _ready() -> void:
	_gate_comp = get_node_or_null("LogicGate")
	_label = get_node_or_null("GateLabel") as Label3D

	var led := get_node_or_null("OutputLed") as MeshInstance3D
	if led != null:
		_led_mat = StandardMaterial3D.new()
		led.material_override = _led_mat

	var interactable := get_node_or_null("Interactable")
	if interactable != null and interactable.has_signal("interacted"):
		if not interactable.is_connected("interacted", _on_interacted):
			interactable.connect("interacted", _on_interacted)

	if _gate_comp != null and _gate_comp.has_signal("output_changed"):
		if not _gate_comp.is_connected("output_changed", _on_output_changed):
			_gate_comp.connect("output_changed", _on_output_changed)

	_apply_gate_config()


func collect_save_state() -> Dictionary:
	return {
		"gate_type": gate_type,
		"invert_output": invert_output,
	}


func restore_save_state(state: Dictionary) -> void:
	if state.has("gate_type"):
		gate_type = String(state["gate_type"])
	if state.has("invert_output"):
		invert_output = bool(state["invert_output"])
	_apply_gate_config()


func _on_interacted(_actor: Node) -> void:
	var idx: int = GATE_TYPES.find(gate_type)
	idx = (idx + 1) % GATE_TYPES.size()
	gate_type = GATE_TYPES[idx]
	_apply_gate_config()


func _apply_gate_config() -> void:
	var idx: int = maxi(GATE_TYPES.find(gate_type), 0)
	if _label != null:
		_label.text = GATE_TYPES[idx]

	var port_b := get_node_or_null("PortIn1") as Node3D
	if port_b != null:
		port_b.visible = (GATE_TYPES[idx] != "NOT")

	if _gate_comp != null:
		var target_inputs: int = 1 if GATE_TYPES[idx] == "NOT" else 2
		_gate_comp.set("gate", idx)
		_gate_comp.set("input_count", target_inputs)
		_gate_comp.set("invert_output", invert_output)
		var arr: Variant = _gate_comp.get("_inputs")
		if arr is Array:
			(arr as Array).resize(target_inputs)
		if _gate_comp.has_method("evaluate"):
			_gate_comp.call("evaluate")
		var out_val: bool = bool(_gate_comp.call("get_output")) if _gate_comp.has_method("get_output") else false
		_on_output_changed(out_val)


func _on_output_changed(value: bool) -> void:
	if _led_mat == null:
		return
	if value:
		_led_mat.albedo_color = Color(0.25, 1.0, 0.35, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.2, 1.0, 0.3, 1.0)
		_led_mat.emission_energy_multiplier = 1.4
	else:
		_led_mat.albedo_color = Color(0.45, 0.1, 0.1, 1.0)
		_led_mat.emission_enabled = true
		_led_mat.emission = Color(0.35, 0.05, 0.05, 1.0)
		_led_mat.emission_energy_multiplier = 0.25
