class_name LogicExplosiveComponent
extends PoweredComponent

## Connects a logic/wire signal to a sibling ExplosiveComponent. When powered,
## either arms the fuse or detonates immediately depending on `instant_detonate`.

@export var explosive_path: NodePath = NodePath("../Explosive")
@export var instant_detonate: bool = false


func _apply_power() -> void:
	if not powered:
		return
	var explosive := get_node_or_null(explosive_path) as ExplosiveComponent
	if explosive == null:
		explosive = ComponentLookup.find_explosive(get_parent())
	if explosive == null:
		return
	if instant_detonate:
		explosive.detonate()
	else:
		explosive.arm()
