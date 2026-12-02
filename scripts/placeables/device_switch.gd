extends Node3D

## Toggleable inline switch with separate Input (blue) and Output (red) ports.
## Press E to flip the switch; wire Painted/Hanging wires to each terminal peg.

@export var description: String = (
	"Toggleable switch with separate Input (blue) and Output (red) terminals. "
	+ "Enable Self Powered to use it as a standalone power breaker."
)
@export var starts_closed: bool = false
@export var self_powered: bool = false


func _ready() -> void:
	var sw := get_node_or_null("LogicSwitch")
	if sw != null:
		sw.set("starts_closed", starts_closed)
		sw.set("is_closed", starts_closed)
		sw.set("self_powered", self_powered)
		if sw.has_method("_reevaluate"):
			sw.call("_reevaluate")
	var inter := get_node_or_null("Interactable")
	if inter != null:
		inter.set("starts_on", starts_closed)
		inter.set("is_on", starts_closed)
