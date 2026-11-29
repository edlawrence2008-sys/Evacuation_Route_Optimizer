extends Node3D

## Cheap corpse left by a dead animal. It has no physics or AI: producers find
## it through the shared spatial food hash and eat it. It despawns on its own.

@export var lifetime: float = 30.0
@export var energy: float = 2.0

var _time: float = 0.0


func _physics_process(delta: float) -> void:
	_time += delta
	if _time >= lifetime:
		queue_free()
