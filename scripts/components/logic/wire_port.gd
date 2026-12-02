class_name WirePort
extends Marker3D

## Physical terminal marker on a placeable device for Painted Wires and
## Hanging Wires.
## - INPUT: receives power from touching nets into `input_index` of target LogicComponent.
## - OUTPUT: feeds target LogicComponent output into touching nets.
## - THROUGH_BLOCK: bridges all wire faces & hanging wires on/around the host block
##   so power passes straight through solid walls/floors/ceilings.

enum Role { INPUT, OUTPUT, THROUGH_BLOCK }

@export var role: Role = Role.INPUT
@export var input_index: int = 0
@export var target_component_path: NodePath
@export var coupling_radius: float = 0.28


func resolve_target_component() -> Node:
	if not target_component_path.is_empty():
		var explicit := get_node_or_null(target_component_path)
		if explicit != null:
			return explicit

	var parent := get_parent()
	if parent == null:
		return null
	for child in parent.find_children("*", "", true, false):
		if child.has_method("receive_input") and child.has_method("get_output"):
			return child
	return null
