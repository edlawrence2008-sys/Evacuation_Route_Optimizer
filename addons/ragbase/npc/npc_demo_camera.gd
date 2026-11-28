extends Camera3D

## Simple demo follow camera. Points at the NPC and keeps it in frame while it
## wanders. Not part of the NPC itself.

@export var target_path: NodePath
@export var offset: Vector3 = Vector3(3.0, 1.8, 3.6)
@export var follow_speed: float = 3.0

var _target: Node3D


func _ready() -> void:
	_target = get_node_or_null(target_path) as Node3D
	if _target != null:
		global_position = _target.global_position + offset
		look_at(_target.global_position + Vector3.UP, Vector3.UP)


func _process(delta: float) -> void:
	if _target == null or not is_instance_valid(_target):
		return
	var desired := _target.global_position + offset
	global_position = global_position.lerp(
		desired,
		1.0 - exp(-follow_speed * delta)
	)
	look_at(_target.global_position + Vector3.UP, Vector3.UP)
