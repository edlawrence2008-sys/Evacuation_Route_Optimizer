class_name LogicSwitchComponent
extends LogicComponent

## Interactive switch component with both an INPUT and an OUTPUT.
## - When `self_powered` is false (default): acts as an inline switch/relay,
##   forwarding input power to output only when the lever is closed (ON).
## - When `self_powered` is true: acts as a powered breaker that outputs ON
##   whenever the lever is closed, regardless of input wire state.

signal switch_toggled(closed: bool)

@export var starts_closed: bool = false
@export var self_powered: bool = false

var is_closed: bool = false
var _input_powered: bool = false


func _ready() -> void:
	is_closed = starts_closed
	super._ready()

	var parent := get_parent()
	if parent != null:
		var interactable := ComponentLookup.find_interactable(parent)
		if interactable != null:
			interactable.is_on = is_closed
			if interactable.toggle_mode:
				if not interactable.toggled.is_connected(_on_toggled):
					interactable.toggled.connect(_on_toggled)
			else:
				if not interactable.interacted.is_connected(_on_interacted):
					interactable.interacted.connect(_on_interacted)

	_reevaluate()


func receive_input(_input_index: int, value: bool) -> void:
	_input_powered = value
	_reevaluate()


func set_closed(closed: bool) -> void:
	if is_closed == closed:
		return
	is_closed = closed
	switch_toggled.emit(is_closed)
	_reevaluate()


func _on_toggled(on: bool) -> void:
	set_closed(on)


func _on_interacted(_actor: Node) -> void:
	set_closed(not is_closed)


func _reevaluate() -> void:
	set_output(is_closed and (self_powered or _input_powered))
