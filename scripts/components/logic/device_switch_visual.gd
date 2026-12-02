class_name DeviceSwitchVisual
extends Node

## Animates the lever tilt and indicator LED on device_switch.tscn.
## Lever angle follows switch closed/open state (`switch_toggled` or `output_changed`),
## while the LED shows green when output is live, amber when closed without input,
## and dark red when open.

@export var lever_path: NodePath = NodePath("../LeverPivot")
@export var indicator_path: NodePath = NodePath("../Indicator")
@export var source_path: NodePath = NodePath("../LogicSwitch")

var _lever: Node3D = null
var _indicator: MeshInstance3D = null
var _source: Node = null
var _mat: StandardMaterial3D = null


func _ready() -> void:
	_lever = get_node_or_null(lever_path) as Node3D
	_indicator = get_node_or_null(indicator_path) as MeshInstance3D
	_source = get_node_or_null(source_path)

	if _indicator != null:
		_mat = StandardMaterial3D.new()
		_indicator.material_override = _mat

	if _source != null:
		if _source.has_signal("output_changed") and not _source.is_connected("output_changed", _on_state_changed):
			_source.connect("output_changed", _on_state_changed)
		if _source.has_signal("switch_toggled") and not _source.is_connected("switch_toggled", _on_state_changed):
			_source.connect("switch_toggled", _on_state_changed)
	_refresh_visual()


func _on_state_changed(_value: bool) -> void:
	_refresh_visual()


func _refresh_visual() -> void:
	var live: bool = false
	var closed: bool = false
	if _source != null:
		if _source.has_method("get_output"):
			live = bool(_source.call("get_output"))
		if "is_closed" in _source:
			closed = bool(_source.get("is_closed"))
		else:
			closed = live

	if _lever != null:
		_lever.rotation.x = deg_to_rad(32.0 if closed else -32.0)

	if _mat != null:
		if live:
			_mat.albedo_color = Color(0.25, 1.0, 0.35, 1.0)
			_mat.emission_enabled = true
			_mat.emission = Color(0.2, 1.0, 0.3, 1.0)
			_mat.emission_energy_multiplier = 1.4
		elif closed:
			_mat.albedo_color = Color(1.0, 0.72, 0.15, 1.0)
			_mat.emission_enabled = true
			_mat.emission = Color(0.95, 0.65, 0.1, 1.0)
			_mat.emission_energy_multiplier = 0.8
		else:
			_mat.albedo_color = Color(0.45, 0.1, 0.1, 1.0)
			_mat.emission_enabled = true
			_mat.emission = Color(0.35, 0.05, 0.05, 1.0)
			_mat.emission_energy_multiplier = 0.25
